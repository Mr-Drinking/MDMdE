// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

extension Task where Failure == Never {
    /// 等它的结果，最多等 `limit`。到时限返回 nil，它照常做下去，不取消：里面多半是停住了、也取消不了的系统调用。
    @available(macOS 13, iOS 16, *)
    @MainActor
    @discardableResult
    public func value(atMost limit: Duration) async -> Success? {
        await withCheckedContinuation { continuation in
            let answer = FirstAnswer(continuation)
            Task<Void, Never> { @MainActor in answer.give(await self.value) }
            Task<Void, Never> { @MainActor in
                try? await Task<Never, Never>.sleep(for: limit)
                answer.give(nil)
            }
        }
    }
}

/// 只认先来的那一个。
@MainActor
private final class FirstAnswer<Value: Sendable> {
    private var continuation: CheckedContinuation<Value?, Never>?

    init(_ continuation: CheckedContinuation<Value?, Never>) { self.continuation = continuation }

    func give(_ value: Value?) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
