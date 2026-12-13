// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 顶栏收起进度的速率限制与平滑过渡。
///
/// 慢拖、正常拖动（变化速率不超过 `maxRate`）保持 1:1 紧跟手指，不引入滞后；
/// 快速拨动或高初速惯性时把进度变化封顶在 `maxRate`（默认 3.6/s，全程约 0.28 秒），
/// 配合界面层的 `easeInOut` 形变曲线，避免顶栏在两三帧里瞬间拍扁。
/// 松手吸附与点击展开走 `easeOut` 过渡，同方向接续限速追赶时按剩余距离匹配初速度收尾。
public struct ScrollChromeDamper: Sendable {
    /// 进度最大直接跟随速率（进度单位/秒）：3.6/s 对应完整收起至少约 0.28 秒，80pt 行程下约 288pt/s 以内 1:1 跟手。
    public static let defaultMaxRate = 3.6
    /// 松手吸附与点击展开的标准过渡时长（秒）。
    public static let defaultSnapDuration = 0.28

    /// 用于计算单帧直跟阈值的帧间隔边界（秒）。
    private static let minFrameInterval = 1.0 / 120.0
    private static let nominalFrameInterval = 1.0 / 60.0
    private static let maxContinuousInterval = 1.0 / 20.0
    /// CSS / CoreAnimation `easeOut` (0, 0, 0.58, 1) 在起点的斜率（6 / 3.48），用于衔接匀速追赶与减速吸附。
    private static let easeOutInitialSlope = 1.0 / 0.58

    private enum Mode: Sendable, Equatable {
        case idle
        /// 按 `maxRate` 匀速追赶目标进度。
        case slew(from: Double, to: Double, start: Double)
        /// 按 `easeOut` 在固定时长内过渡到目标进度。
        case snap(from: Double, to: Double, start: Double, duration: Double)
    }

    public let maxRate: Double
    public let snapDuration: Double
    /// 最终要到达的进度（0...1）。
    public private(set) var target: Double

    private var mode: Mode = .idle
    private var lastSampleTime: Double?

    public init(
        initialProgress: Double = 1,
        maxRate: Double = defaultMaxRate,
        snapDuration: Double = defaultSnapDuration
    ) {
        self.target = Self.clamp(initialProgress)
        self.maxRate = max(0.01, maxRate)
        self.snapDuration = max(0, snapDuration)
    }

    /// 在时刻 `time` 应当画到屏幕上的进度（0...1）。纯读取，不改状态，适合在渲染回调里调用。
    public func presentedProgress(at time: Double) -> Double {
        switch mode {
        case .idle:
            return target
        case let .slew(from, to, start):
            let elapsed = max(0, time - start)
            let distance = to - from
            let travel = elapsed * maxRate
            if travel >= abs(distance) {
                return to
            }
            return from + (distance > 0 ? travel : -travel)
        case let .snap(from, to, start, duration):
            guard duration > 0 else { return to }
            let u = (time - start) / duration
            if u >= 1 { return to }
            if u <= 0 { return from }
            return from + (to - from) * Self.easeOut(u)
        }
    }

    /// 过渡预计结束的时刻；静止时为 `nil`。
    public var estimatedEndTime: Double? {
        switch mode {
        case .idle:
            return nil
        case let .slew(from, to, start):
            return start + abs(to - from) / maxRate
        case let .snap(_, _, start, duration):
            return start + duration
        }
    }

    /// 距离过渡结束还剩多少秒。
    public func remainingDuration(at time: Double) -> Double {
        guard let end = estimatedEndTime else { return 0 }
        return max(0, end - time)
    }

    /// 此刻是否仍有未播完的追赶或吸附过渡。
    public func isAnimating(at time: Double) -> Bool {
        remainingDuration(at: time) > 0
    }

    /// 手指重新按下时，若仍有未播完的过渡，返回屏幕上的当前进度并立刻停在原地，交给手指续拖。
    public mutating func takeOverIfAnimating(at time: Double) -> Double? {
        guard isAnimating(at: time) else {
            mode = .idle
            return nil
        }
        let current = presentedProgress(at: time)
        target = current
        mode = .idle
        lastSampleTime = time
        return current
    }

    /// 喂入模型算出的最新目标进度。
    /// - Parameters:
    ///   - newTarget: 模型给出的进度（0...1）。
    ///   - animated: 是否需要吸附 / 展开过渡动画（如松手吸附、点击恢复、文末重拖展开）。
    ///   - time: 当前时间戳（秒，与 `presentedProgress(at:)` 同基准）。
    public mutating func track(target newTarget: Double, animated: Bool, at time: Double) {
        let clampedTarget = Self.clamp(newTarget)
        let current = presentedProgress(at: time)
        if remainingDuration(at: time) <= 0 {
            mode = .idle
        }
        let previousTime = lastSampleTime
        lastSampleTime = time

        if animated {
            if case let .snap(_, to, _, _) = mode, abs(to - clampedTarget) <= 1e-6 {
                return
            }
            target = clampedTarget
            let distance = clampedTarget - current
            guard abs(distance) > 1e-6 else {
                mode = .idle
                return
            }
            let duration: Double
            if case let .slew(from, to, _) = mode, (to - from) * distance > 0 {
                // 同方向接续匀速追赶：令 easeOut 初速度等于 maxRate，避免收尾突慢或顿挫
                let matched = abs(distance) * Self.easeOutInitialSlope / maxRate
                duration = min(snapDuration, matched)
            } else {
                duration = snapDuration
            }
            mode = duration > 0
                ? .snap(from: current, to: clampedTarget, start: time, duration: duration)
                : .idle
            return
        }

        // 目标没变且仍在过渡中：保持原过渡不动，避免重复回调引入时间重锚抖动
        if clampedTarget == target, mode != .idle {
            return
        }

        target = clampedTarget
        let remaining = clampedTarget - current
        if abs(remaining) <= 1e-6 {
            mode = .idle
            return
        }

        switch mode {
        case .idle, .snap:
            let limit = stepLimit(since: previousTime, at: time)
            if abs(remaining) <= limit {
                mode = .idle
            } else {
                let firstStep = current + (remaining > 0 ? limit : -limit)
                mode = .slew(from: firstStep, to: clampedTarget, start: time)
            }
        case let .slew(from, oldTo, start):
            if (oldTo - from) * remaining > 0 {
                // 同方向延伸或微调目标：保留起点和起始时刻，整段保持严格恒定斜率
                mode = .slew(from: from, to: clampedTarget, start: start)
            } else {
                let limit = stepLimit(since: previousTime, at: time)
                if abs(remaining) <= limit {
                    mode = .idle
                } else {
                    let firstStep = current + (remaining > 0 ? limit : -limit)
                    mode = .slew(from: firstStep, to: clampedTarget, start: time)
                }
            }
        }
    }

    /// 过渡到点后收口为静止态。返回是否已收口。
    @discardableResult
    public mutating func settle(at time: Double) -> Bool {
        guard remainingDuration(at: time) <= 0 else { return false }
        mode = .idle
        return true
    }

    /// 立即重置到指定进度，不播动画（换页、进入编辑态、退回后台等）。
    public mutating func reset(to value: Double) {
        target = Self.clamp(value)
        mode = .idle
        lastSampleTime = nil
    }

    // MARK: - 内部

    private func stepLimit(since previousTime: Double?, at time: Double) -> Double {
        let dt: Double
        if let previousTime, time > previousTime {
            let raw = time - previousTime
            dt = raw <= Self.maxContinuousInterval
                ? max(Self.minFrameInterval, raw)
                : Self.nominalFrameInterval
        } else {
            dt = Self.nominalFrameInterval
        }
        return dt * maxRate
    }

    private static func clamp(_ value: Double) -> Double {
        min(1, max(0, value))
    }

    /// 标准三次贝塞尔 `easeOut`（控制点 `(0, 0)` 与 `(0.58, 1)`，对应 SwiftUI `UnitCurve.easeOut`）。
    static func easeOut(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        // x(t) = 3(1-t)t^2 * 0.58 + t^3 = 1.74 t^2 - 0.74 t^3
        // y(t) = 3(1-t)t^2 + t^3 = 3 t^2 - 2 t^3
        var t = x.squareRoot()
        for _ in 0..<8 {
            let f = (1.74 - 0.74 * t) * t * t - x
            let df = (3.48 - 2.22 * t) * t
            if abs(df) < 1e-12 { break }
            t = min(1, max(0, t - f / df))
        }
        return (3 - 2 * t) * t * t
    }
}
