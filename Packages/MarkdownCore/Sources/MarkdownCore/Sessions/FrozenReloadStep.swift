// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

/// 重载冻结文稿时，一篇的一步（打开，或复读）。做完、到时限、iCloud 再次冻结，谁先到算谁。
/// 打开和协调读盘取消不了，系统可能一直不回。这一步结束以后不再等它们，会话队列随即让出来，另存、关页和下一次重载照常进行。
@available(macOS 14, iOS 17, *)
@MainActor
final class FrozenReloadStep {
    typealias Outcome = DocumentSessionCore.ReloadFrozenOutcome

    private let stillNormal: () -> Bool
    private var result: Outcome??
    private var observers: [() -> Void] = []

    init(stillNormal: @escaping () -> Bool) { self.stillNormal = stillNormal }

    /// 这一步还没结束，iCloud 也还正常。等过任何东西以后都要再看一次。
    var isCurrent: Bool { result == nil && stillNormal() }

    /// 只认第一次。`nil` 表示已暂存好，等下一步。
    func finish(_ outcome: Outcome?) {
        guard result == nil else { return }
        result = .some(outcome)
        let waiting = observers
        observers = []
        for observer in waiting { observer() }
    }

    func wait() async -> Outcome? {
        if result == nil {
            await withCheckedContinuation { continuation in observers.append { continuation.resume() } }
        }
        return result ?? .stayedFrozen
    }

    /// 等一件可能停在文件协调上的事。这一步先结束了就返回 nil；那件事晚些做完时交给 `late` 收尾。
    func waiting<Value: Sendable>(
        for work: @escaping @MainActor () async -> Value, late: @escaping @MainActor (Value) -> Void = { _ in }
    ) async -> Value? {
        guard result == nil else { return nil }
        return await withCheckedContinuation { continuation in
            var answered = false
            observers.append {
                guard !answered else { return }
                answered = true
                continuation.resume(returning: nil)
            }
            Task {
                let value = await work()
                guard !answered else { return late(value) }
                answered = true
                continuation.resume(returning: value)
            }
        }
    }
}
