// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore
import Synchronization

/// 登记本 App 正在执行的文件操作地址（改名、移动、删除，含纯大小写两步改名的临时名）。
/// 协调队列上的 `NSFilePresenter` 回调据此区分「应用内操作」与「外部修改」，避免内部操作误触发「已移走」。
nonisolated final class InternalFileOperationRegistry: Sendable {
    private struct Entry: Sendable {
        let token: UUID
        var keys: Set<PathIdentity>
        var expiresAt: Date?
    }

    private let entries = Mutex<[UUID: Entry]>([:])
    /// 回调可能在协调块返回后晚一拍到达，保留极短宽限期以覆盖异步投递。
    private static let graceInterval: TimeInterval = 0.5

    @discardableResult
    func begin(urls: [URL]) -> UUID {
        let token = UUID()
        let keys = Set(urls.map { Self.key(for: $0) })
        entries.withLock { map in
            Self.pruneExpired(&map, now: Date())
            map[token] = Entry(token: token, keys: keys, expiresAt: nil)
        }
        return token
    }

    func add(urls: [URL], to token: UUID) {
        let extra = urls.map { Self.key(for: $0) }
        entries.withLock { map in
            guard var entry = map[token] else { return }
            entry.keys.formUnion(extra)
            map[token] = entry
        }
    }

    func end(_ token: UUID) {
        entries.withLock { map in
            guard var entry = map[token] else { return }
            entry.expiresAt = Date().addingTimeInterval(Self.graceInterval)
            map[token] = entry
        }
    }

    func withOperation<T>(urls: [URL], _ body: () throws -> T) rethrows -> T {
        let token = begin(urls: urls)
        defer { end(token) }
        return try body()
    }

    func withOperation<T>(urls: [URL], _ body: () async throws -> T) async rethrows -> T {
        let token = begin(urls: urls)
        defer { end(token) }
        return try await body()
    }

    func contains(_ url: URL) -> Bool {
        let target = Self.key(for: url)
        let now = Date()
        return entries.withLock { map in
            Self.pruneExpired(&map, now: now)
            return map.values.contains { entry in
                entry.keys.contains { existing in
                    target == existing || PathIdentity.isStrictDescendant(target.key, of: existing.key, caseSensitive: false)
                }
            }
        }
    }

    private static func key(for url: URL) -> PathIdentity {
        PathIdentity(url.resolvingSymlinksInPath().standardizedFileURL.path, caseSensitive: false)
    }

    private static func pruneExpired(_ map: inout [UUID: Entry], now: Date) {
        map = map.filter { _, entry in
            guard let expiresAt = entry.expiresAt else { return true }
            return expiresAt > now
        }
    }
}
