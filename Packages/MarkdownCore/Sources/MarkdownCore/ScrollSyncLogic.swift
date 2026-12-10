// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 并排时编辑区和预览互相带着滚（作者定，2026-12-10）。两个方向用同一套规则：
///   · 用户正在动的那一边领头：开始拖动哪一边，就由哪一边带另一边；在编辑区打字、开始编辑也算动了编辑区；
///   · 跟着走的那一边被程序滚动时也会报位置，这些一律不回传，两边不会互相拉扯；
///   · 位置用源码行号表示（0 基，带小数：12.5 是第 12 行与下一行之间的一半），两边各自把行号换算成自己的滚动位置；
///   · 和上次发出去的差不到 `minimumDelta` 行就不发。
/// 一开始由编辑区领头（进入并排时人在编辑区）。
public struct ScrollSyncLogic: Sendable, Equatable {
    public enum Side: Sendable, Equatable {
        case editor
        case preview

        public var other: Side { self == .editor ? .preview : .editor }
    }

    /// 正在领头的一边
    public private(set) var leader: Side
    /// 小于这个行数的变化不发。只为省掉重复的调用：一个很长的段落在源码里只有一行，
    /// 门槛大了另一边会一跳一跳地跟（0.08 行乘上几百点高的段落就是一二十点）。
    public let minimumDelta: Double
    private var lastSentLine: Double?

    public init(leader: Side = .editor, minimumDelta: Double = 0.002) {
        self.leader = leader
        self.minimumDelta = max(0, minimumDelta)
    }

    /// 用户开始拖动这一边（或在编辑区打字、开始编辑）：从这时起由这一边带另一边。
    public mutating func userDidInteract(with side: Side) {
        guard side != leader else { return }
        leader = side
        // 换了方向，上一次发出的行号是另一边的，不能拿来比
        lastSentLine = nil
    }

    /// 某一边报来它顶端对应的源码行号。返回另一边该滚到的行号；nil 表示不用动：
    /// 这一边是在跟着走（程序滚动的回声），或者和上次发出去的几乎一样。
    public mutating func topLineDidChange(_ line: Double, on side: Side) -> Double? {
        guard side == leader, line.isFinite else { return nil }
        let target = max(0, line)
        if let lastSentLine, abs(lastSentLine - target) < minimumDelta { return nil }
        lastSentLine = target
        return target
    }
}
