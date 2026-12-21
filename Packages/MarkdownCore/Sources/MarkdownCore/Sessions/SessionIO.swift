// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 会话读到的正文与修改时间必须来自同一次协调读取。
public struct SessionFileContents: Sendable {
    public let data: Data
    public let modDate: Date?

    public init(data: Data, modDate: Date?) {
        self.data = data
        self.modDate = modDate
    }
}

/// 指纹是正文的摘要。占位符只有文件信息，不能用空正文的指纹代替。
public struct SessionFileInfo: Equatable, Sendable {
    public let modificationDate: Date?
    public let fingerprint: Data?
    public let isPlaceholder: Bool

    public init(modificationDate: Date?, fingerprint: Data?, isPlaceholder: Bool) {
        self.modificationDate = modificationDate
        self.fingerprint = fingerprint
        self.isPlaceholder = isPlaceholder
    }
}

/// 读当前原件时不触发呈现者保存。读冲突版本时允许协调器下载它。
@MainActor
public protocol SessionFileSystem {
    func modificationDate(at url: URL) -> Date?
    func info(at url: URL) async throws -> SessionFileInfo
    func read(at url: URL, version: Bool) async throws -> SessionFileContents
    @available(macOS 14, iOS 17, *)
    func writeCopy(_ data: Data, in folder: URL, base: String, ext: String, createDirectory: Bool, guarding targetGuard: ConflictTarget?) async throws -> String
    func move(from source: URL, to target: URL) async throws
    func move(from source: URL, to target: URL, isCurrent: @escaping @Sendable () -> Bool) async throws
    func sameFile(_ lhs: URL, _ rhs: URL) -> Bool
    func isSameOrDescendant(_ candidate: URL, of ancestor: URL) -> Bool
    func fileExists(at url: URL) -> Bool
    func isPlaceholder(at url: URL) -> Bool
    func isParentAccessible(for url: URL) -> Bool
    func isCloudUnavailable(at url: URL) -> Bool
    func supportsCaseSensitiveNames(at url: URL) -> Bool?
}

public extension SessionFileSystem {
    func move(from source: URL, to target: URL, isCurrent: @escaping @Sendable () -> Bool) async throws {
        guard isCurrent() else { throw CancellationError() }
        try await move(from: source, to: target)
    }
    func isPlaceholder(at url: URL) -> Bool { false }
    func isParentAccessible(for url: URL) -> Bool { true }
    func isCloudUnavailable(at url: URL) -> Bool { false }
    func supportsCaseSensitiveNames(at url: URL) -> Bool? { nil }
}

/// 文件呈现者在回调入口已同步递增序号并暂停或永久锁死写盘；
/// 仅临时暂停（仅大小写/NFC 改动、原子写入删除核对）可通过 `confirmTemporaryPause` 解除。
@MainActor
public protocol SessionFileEvents: AnyObject {
    var latestPresentedEvent: UInt64 { get }
    /// 完成换址后才公布，供通知还没送到时的重扫和借用复核。地址为空表示删除。
    var lastCompletedPresentation: (sequence: UInt64, destination: URL?)? { get }
    var onPresentedItemDidChange: (() -> Void)? { get set }
    var onPresentedItemDidMove: ((_ oldURL: URL, _ newURL: URL, _ sequence: UInt64) -> Void)? { get set }
    var onPresentedItemWillBeDeleted: ((_ sequence: UInt64) -> Void)? { get set }
    func confirmTemporaryPause(_ sequence: UInt64)
}

@MainActor
public protocol SessionClock {
    var now: Date { get }
    func schedule(afterMilliseconds delay: Int, _ action: @escaping @MainActor () async -> Void) -> SessionTimer
}

@MainActor
public struct SessionTimer {
    private let cancellation: () -> Void
    public init(cancel: @escaping () -> Void) { cancellation = cancel }
    public func cancel() { cancellation() }
}

public struct SystemSessionClock: SessionClock {
    public init() {}
    public var now: Date { Date() }

    public func schedule(afterMilliseconds delay: Int, _ action: @escaping @MainActor () async -> Void) -> SessionTimer {
        let task = Task {
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
            guard !Task.isCancelled else { return }
            await action()
        }
        return SessionTimer { task.cancel() }
    }
}
