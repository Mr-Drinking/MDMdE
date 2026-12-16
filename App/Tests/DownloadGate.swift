// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
@testable import MDMdE

/// 由测试控制的底层下载（`ICloudDownloadStateTests`、`InFlightDownloadsTests` 共用）：每次调用记一笔，
/// 停在那里等测试放行（`succeed`）、让它失败（`fail`），或者等它被取消。调用从 0 数起。
final class DownloadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var waiting: [Int: CheckedContinuation<Void, any Error>] = [:]
    /// 调用还没停稳就先到的结果
    private var early: [Int: Result<Void, any Error>] = [:]
    private var cancelled: Set<Int> = []
    private var _endsWhenCancelled = true

    /// 被取消的调用是不是马上以「已取消」结束。设成 false 时它留在那里，等测试用 `fail` 让它结束：
    /// 当作底层的下载收到取消以后过一会儿才停下来。
    var endsWhenCancelled: Bool {
        get { lock.withLock { _endsWhenCancelled } }
        set { lock.withLock { _endsWhenCancelled = newValue } }
    }

    /// 一共被调了几次。
    var callCount: Int { lock.withLock { calls } }
    /// 收到过取消的是第几次调用。
    var cancelledCalls: [Int] { lock.withLock { cancelled.sorted() } }

    /// 停在这里，等测试给这一次调用一个结果。
    func hold() async throws {
        let index = lock.withLock { () -> Int in
            calls += 1
            return calls - 1
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let ready = lock.withLock { () -> Result<Void, any Error>? in
                    if let outcome = early.removeValue(forKey: index) { return outcome }
                    if cancelled.contains(index), _endsWhenCancelled { return .failure(ICloudDownloadError.cancelled) }
                    waiting[index] = continuation
                    return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                cancelled.insert(index)
                return _endsWhenCancelled ? waiting.removeValue(forKey: index) : nil
            }
            continuation?.resume(throwing: ICloudDownloadError.cancelled)
        }
    }

    /// 当作 `WorkspaceStore` 的底层下载用：放行以后像系统那样把占位文件换成真文件，内容是「# 文件名」。
    func download(logicalURL: URL, placeholderURL: URL?) async throws -> URL {
        try await hold()
        if let placeholderURL {
            try? FileManager.default.removeItem(at: placeholderURL)
        }
        try Data("# \(logicalURL.lastPathComponent)\n".utf8).write(to: logicalURL)
        return logicalURL
    }

    func succeed(_ index: Int) {
        finish(index, with: .success(()))
    }

    func fail(_ index: Int, with error: any Error) {
        finish(index, with: .failure(error))
    }

    private func finish(_ index: Int, with outcome: Result<Void, any Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            if let continuation = waiting.removeValue(forKey: index) { return continuation }
            early[index] = outcome
            return nil
        }
        continuation?.resume(with: outcome)
    }
}
