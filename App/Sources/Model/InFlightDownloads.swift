// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 同一路径的并发下载去重（从 WorkspaceStore.swift 拆出，修复重构计划 3E-3）。
// 这个类型只管「谁在等哪一次下载」，不知道文件索引和同步状态：算数的那一次下载成功、失败、撤下的时候，
// 报给开它的人（`Observer`），由那边去改自己的状态（`WorkspaceStore.ensureDownloaded`）。
// 只要文件、不改状态的用 `download`：冻结后的重新载入，预览里的图片和视频。

import Foundation

/// 正在进行的按需下载，按路径记（工作区里的 `WorkspacePath`，预览那边是磁盘地址）。同一路径的请求共用一个底层的下载任务：
///   · 后来的请求搭在正在进行的那一次上（`join`），不另开；
///   · 等待的人各自可以取消，只是自己不等了；一个不剩，才取消底层的任务；
///   · 搭不上的时候另开一次（`start`），顶掉表里原来的那一次。搭不上有两种：原来那一次已经被取消、还没停下来；
///     或者这次要等最新版，而原来那一次只求有内容。被顶掉的照常跑完，把结果交给等它的人，
///     但它的经过不再报给 `Observer`：这个路径现在算数的是新的那一次。
final class InFlightDownloads<Path: Hashable> {
    /// 算数的那一次下载的经过，报给开它的人。都在主线程上调，先后固定：
    /// `succeeded`（有人要求的话接着等 `rescan`）或者 `failed`，然后 `ended`，最后等待的人才拿到结果。
    /// 所以等待的人拿到结果的时候，开它的人已经把自己的状态改完了。
    struct Observer {
        /// 下载成功了。这时这个路径还在表里。
        var succeeded: @MainActor () -> Void
        /// 成功以后，等待的人里有人要求重新扫描（`rescanOnComplete`）：等它做完再撤下、交结果。
        var rescan: @MainActor () async -> Void
        /// 下载失败，或者被取消了。这时这个路径还在表里。
        var failed: @MainActor (any Error) -> Void
        /// 这个路径从表里撤下了。等 `rescan` 的时候被新的一次顶掉的话，不调。
        var ended: @MainActor () -> Void
    }

    /// 一次下载和等它的人。由 `join`、`start` 交出，拿到以后调 `wait()` 等结果。
    final class Download {
        fileprivate let task: Task<URL, any Error>
        fileprivate let waitForCurrent: Bool
        fileprivate var needsRescan: Bool
        private var waiters: [UUID: CheckedContinuation<URL, any Error>] = [:]
        private var result: Result<URL, any Error>?

        fileprivate init(task: Task<URL, any Error>, waitForCurrent: Bool, needsRescan: Bool) {
            self.task = task
            self.waitForCurrent = waitForCurrent
            self.needsRescan = needsRescan
        }

        /// 等这一次下载的结果。调用的任务被取消时马上报 `ICloudDownloadError.cancelled`，别的等待者不受影响；
        /// 等待的人一个不剩、结果又还没出来，底层的下载跟着取消。
        func wait() async throws -> URL {
            let waiterID = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if let result {
                        continuation.resume(with: result)
                        return
                    }
                    if Task.isCancelled {
                        continuation.resume(throwing: ICloudDownloadError.cancelled)
                        cancelWaiter(waiterID)
                        return
                    }
                    waiters[waiterID] = continuation
                }
            } onCancel: {
                Task { @MainActor in
                    self.cancelWaiter(waiterID)
                }
            }
        }

        private func cancelWaiter(_ waiterID: UUID) {
            if let continuation = waiters.removeValue(forKey: waiterID) {
                continuation.resume(throwing: ICloudDownloadError.cancelled)
            }
            if waiters.isEmpty, result == nil {
                task.cancel()
            }
        }

        /// 结果出来了：记下，交给所有等着的人。以后再来等的直接拿到它。
        fileprivate func settle(_ outcome: Result<URL, any Error>) {
            guard result == nil else { return }
            result = outcome
            let pending = waiters
            waiters.removeAll()
            for continuation in pending.values {
                continuation.resume(with: outcome)
            }
        }
    }

    /// 每个路径现在算数的那一次下载。
    private var current: [Path: Download] = [:]

    /// 先从表里撤下，再取消，避免底层在取消后才返回的结果改动新容器的状态。
    func invalidate(where matches: (Path) -> Bool) -> [Path] {
        let paths = current.keys.filter(matches)
        for path in paths {
            guard let old = current.removeValue(forKey: path) else { continue }
            old.task.cancel()
            old.settle(.failure(ICloudDownloadError.cancelled))
        }
        return paths
    }

    /// 搭上这个路径正在进行的那一次下载；搭不上（没有、已经被取消，或者这次要等最新版而它不等）时返回 nil，
    /// 调用方看要不要用 `start` 另开。`rescanOnComplete` 为 true 时，这一次下载成功以后会先重新扫描。
    func join(path: Path, waitForCurrent: Bool, rescanOnComplete: Bool) -> Download? {
        guard let existing = current[path],
              !existing.task.isCancelled,
              !waitForCurrent || existing.waitForCurrent
        else { return nil }
        if rescanOnComplete {
            existing.needsRescan = true
        }
        return existing
    }

    /// 只要文件、不用跟着改状态时用：搭得上就搭，搭不上另开一次，等它的结果。
    func download(path: Path, operation: @escaping @Sendable () async throws -> URL) async throws -> URL {
        let download = join(path: path, waitForCurrent: false, rescanOnComplete: false) ?? start(
            path: path, waitForCurrent: false, rescanOnComplete: false, operation: operation,
            observer: Observer(succeeded: {}, rescan: {}, failed: { _ in }, ended: {})
        )
        return try await download.wait()
    }

    /// 给这个路径新开一次下载，记成它现在算数的那一次。`operation` 是底层的下载，在这个函数返回以后才开始跑，
    /// 所以返回之前 `observer` 里的哪一个都不会被调。
    func start(
        path: Path,
        waitForCurrent: Bool,
        rescanOnComplete: Bool,
        operation: @escaping @Sendable () async throws -> URL,
        observer: Observer
    ) -> Download {
        let task = Task { try await operation() }
        let download = Download(task: task, waitForCurrent: waitForCurrent, needsRescan: rescanOnComplete)
        current[path] = download

        Task { @MainActor [weak self] in
            // 每一步之前都重新看一眼它是不是还算数：等底层任务、等重新扫描的时候，都可能被新的一次顶掉
            let outcome: Result<URL, any Error>
            do {
                let readyURL = try await task.value
                if let self, self.current[path] === download {
                    observer.succeeded()
                    if download.needsRescan {
                        await observer.rescan()
                    }
                }
                outcome = .success(readyURL)
            } catch {
                if let self, self.current[path] === download {
                    observer.failed(error)
                }
                outcome = .failure(error)
            }
            if let self, self.current[path] === download {
                self.current.removeValue(forKey: path)
                observer.ended()
            }
            download.settle(outcome)
        }
        return download
    }
}
