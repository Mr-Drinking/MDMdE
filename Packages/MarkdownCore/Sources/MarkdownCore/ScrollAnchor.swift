// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 滚动锚定：排完一轮，看着的那一段自己挪了多少，滚动位置就补多少，正文在屏幕上不动。
///
/// 没排过的段落高度是估的，往上滚到那里才有真的高度，下面各段的坐标跟着变（docs/pitfalls/editor-layout.md）。
/// 手指走的那一步只改滚动位置，不改坐标，所以不用另外记：同一段两轮画出来的坐标之差，全是排版造成的。
///
/// 文本视图也会自己补，总是在更新内容总高的时候。要抢在它前面，一排完就补；两轮之间总高变过，说明它已经补过了，这一轮不插手。
public struct ScrollAnchor: Sendable {
    /// 画出来的一段。`start` 是段首在正文里的位置，`minY` 是它在滚动视图里的坐标。
    public struct Paragraph: Sendable, Equatable {
        public let start: Int
        public let minY, height: Double

        public init(start: Int, minY: Double, height: Double) {
            self.start = start
            self.minY = minY
            self.height = height
        }
    }

    /// 差不到半点不算动：滚动位置按像素取整。
    private static let tolerance = 0.5
    /// 一轮运行循环里最多补几次。平常补一次就稳；和文本视图来回改、停不下来时，宁可跳一下，也不能把界面卡死。
    /// 不能只数接连补了几次：来回改的时候，中间会隔着没动的一轮。
    static let maxCorrections = 5

    /// 上一轮画出来的各段。只认排完那一刻的：之后 TextKit 还会改坐标，画面不跟着动。
    private var drawn: [Paragraph] = []
    private var contentHeight = 0.0
    private var corrections = 0

    public init() {}

    /// 正文变了：段首在正文里的位置都不一样了，和上一轮的对不上号。
    public mutating func forget() { drawn = [] }

    /// 排完一轮，只记着画在哪儿，不补。程序在滚的时候用，滚完手指一动就接得上。
    public mutating func remember(_ paragraphs: [Paragraph], contentHeight: Double) {
        drawn = paragraphs
        self.contentHeight = contentHeight
    }

    /// 排完一轮，画出了这些段。看着的那一段挪了，返回滚动位置该改成多少。
    ///
    /// 看着的是两轮都画了、上一轮就在屏幕上的最靠上一段（`visible` 是正文露出来的那一截屏幕）。一下跳到远处，没有这样的段落，就不补。
    public mutating func didDraw(
        _ paragraphs: [Paragraph], contentHeight: Double, scrollY: Double, visible: Range<Double>, limits: ClosedRange<Double>
    ) -> Double? {
        let before = contentHeight == self.contentHeight ? drawn : []
        remember(paragraphs, contentHeight: contentHeight)
        var drift = 0.0
        for old in before where old.minY + old.height - scrollY > visible.lowerBound && old.minY - scrollY < visible.upperBound {
            guard let now = paragraphs.first(where: { $0.start == old.start }) else { continue }
            drift = now.minY - old.minY
            break
        }
        // 到头了只补到边上；橡皮筋拉过了头不碰
        let target = min(max(scrollY + drift, limits.lowerBound), limits.upperBound)
        let isBouncing = scrollY < limits.lowerBound - Self.tolerance || scrollY > limits.upperBound + Self.tolerance
        guard abs(drift) > Self.tolerance, abs(target - scrollY) > Self.tolerance, !isBouncing, corrections < Self.maxCorrections else { return nil }
        corrections += 1
        return target
    }

    /// 这一轮运行循环过去了，重新数。
    public mutating func turnDidEnd() { corrections = 0 }
}
