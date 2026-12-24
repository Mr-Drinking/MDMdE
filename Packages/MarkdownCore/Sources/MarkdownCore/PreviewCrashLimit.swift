// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 预览的网页进程没了，要不要自动重新载入（ADR-003「网页进程没了」）。
///
/// 接连没了两次就停下，让用户决定。画好了不算过去，画好以后撑过 `steadyTime` 才算：图片是字、公式和图都画好以后才解码的，
/// 图太多的文稿画完才超出内存。一画好就从头数，会一直重载、反复白屏。
@available(macOS 13, iOS 16, *)
public struct PreviewCrashLimit: Equatable, Sendable {
    /// 和WebKit一样：App自己不处理时，它只自动重新载入一次，载入完过30秒才从头数。
    public static let steadyTime: Duration = .seconds(30)

    private enum State: Equatable {
        /// 还没没过，或者从头数了。
        case fresh
        /// 没了一次，还没重新画好。
        case crashed
        /// 没了一次以后，头一回画好的时候。
        case drawn(ContinuousClock.Instant)
        /// 接连没了两次，停下了。
        case stopped
    }

    private var state = State.fresh

    public init() {}

    /// 停下了，等用户点「重新载入」。
    public var hasStopped: Bool { state == .stopped }

    /// 字、公式和图都画好了。并排打字时一遍遍重画，只记头一回，不往后推。
    public mutating func pageDidDraw(at now: ContinuousClock.Instant) {
        // 停下以后改了设置，也会重新载入
        if state == .crashed || state == .stopped { state = .drawn(now) }
    }

    /// 网页进程没了。返回要不要自动重新载入。
    public mutating func pageDidCrash(at now: ContinuousClock.Instant) -> Bool {
        let reloads = switch state {
        case .fresh: true
        case .crashed, .stopped: false
        case .drawn(let since): since.duration(to: now) >= Self.steadyTime
        }
        state = reloads ? .crashed : .stopped
        return reloads
    }

    /// 从头数：换了文稿，用户点了「重新载入」，回到了前台。
    public mutating func startOver() { state = .fresh }
}
