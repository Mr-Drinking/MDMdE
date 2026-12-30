// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
@testable import MarkdownCore

/// 用整数毫秒排序。同一时刻按登记顺序，包括回调再登记的任务。
@MainActor
final class ManualSessionClock: SessionClock {
    private struct Job {
        let time: Int
        let id: Int
        let action: @MainActor () async -> Void
    }

    private var elapsed = 0
    private var lastID = 0
    private var jobs: [Job] = []
    var now: Date { Date(timeIntervalSince1970: Double(elapsed) / 1000) }

    func schedule(afterMilliseconds delay: Int, _ action: @escaping @MainActor () async -> Void) -> SessionTimer {
        precondition(delay >= 0)
        lastID += 1
        let id = lastID
        jobs.append(Job(time: elapsed + delay, id: id, action: action))
        jobs.sort { ($0.time, $0.id) < ($1.time, $1.id) }
        return SessionTimer { [weak self] in self?.jobs.removeAll { $0.id == id } }
    }

    /// 到点的任务另起，不等它做完（协调被挂住时任务会一直等）。随机序列收尾时等它们结束。
    private(set) var startedActions: [Task<Void, Never>] = []

    /// `waiting` 为假时到点的任务各自另起：任务可能停在被挂住的协调上，推进时钟不能跟着卡住。
    func advance(by milliseconds: Int, waiting: Bool = true) async {
        precondition(milliseconds >= 0)
        let limit = elapsed + milliseconds
        while let first = jobs.first, first.time <= limit {
            jobs.removeFirst()
            elapsed = first.time
            if waiting {
                await first.action()
            } else {
                startedActions.append(Task { await first.action() })
                await Task.yield()
            }
        }
        elapsed = limit
    }
}

/// 模拟协调器不回调。测试等到确实进了协调区再继续，不猜测任务何时开始。
@MainActor
final class CoordinationBarrier {
    struct NotReached: Error {}

    private var observer: CheckedContinuation<Void, Error>?
    private var waiting: CheckedContinuation<Void, Never>?

    /// 只挂起下一次协调，别的文稿仍能写。若回归使流程提前返回，测试直接报错。
    func start<T: Sendable>(_ action: @escaping @MainActor () async throws -> T) async throws -> Task<T, Error> {
        let task = Task {
            defer {
                observer?.resume(throwing: NotReached())
                observer = nil
            }
            return try await action()
        }
        try await withCheckedThrowingContinuation { observer = $0 }
        return task
    }

    func enter() async {
        guard let observer else { return }
        self.observer = nil
        observer.resume()
        await withCheckedContinuation { waiting = $0 }
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}

@MainActor
final class MemoryFileSystem: SessionFileSystem {
    enum Failure: Error {
        case noSpace, permissionDenied, interrupted, missing, changed, exists, cloudUnavailable, notDownloaded, nameTooLong
    }

    private struct Entry {
        let url: URL
        let data: Data
        let date: Date
        let placeholder: Bool
    }

    struct WriteEvent: Equatable {
        let url: URL
        let text: String
        let writerID: Int?
    }

    /// 同一地址上谁写了什么、会话读进了什么，按发生先后记。随机序列据此检查会话有没有盖掉没读到的外部修改。
    enum HistoryEntry: Equatable {
        case external(String)
        case session(String)
        case adopted(String)
    }

    let clock: ManualSessionClock
    private let caseSensitive: Bool
    private var entries: [String: Entry] = [:]
    private(set) var writeLog: [WriteEvent] = []
    private var barrier: CoordinationBarrier?
    private var holding = false
    private var held: [(id: UUID, resume: CheckedContinuation<Void, Never>)] = []
    private var histories: [String: [HistoryEntry]] = [:]
    private var revision = 0
    var cloudAvailable = true
    /// 工作区记的 iCloud 冻没冻，会话池来读。平时接着，要冻结的用例自己送信号。
    var iCloudFreeze = ICloudFreezeMachine(initiallyNormal: true)
    var writeFailure: Failure?
    var moveFailure: Failure?
    var readFailure: Failure?
    /// 修改时间看得到，内容却读不出来。
    var contentFailure: Failure?
    private(set) var interruptedBytes: Data?
    private var activeWrites = 0
    private(set) var peakWrites = 0
    private(set) var originalAttempts = 0
    /// 会话写原件时盖掉的那些字节，按先后记。
    private(set) var overwritten: [Data] = []

    private func startWrite() {
        activeWrites += 1
        peakWrites = max(peakWrites, activeWrites)
    }
    private(set) var copies: [URL] = []
    /// 每个事件一组送达时间，空组丢失，多个时间重复，跨组可乱序。
    var deliveryDelays: [[Int]] = []
    var moveObservers: [(URL, URL) -> Void] = []
    var changeObservers: [(URL) -> Void] = []
    var deletionObservers: [(URL) -> Void] = []

    init(caseSensitive: Bool = true, clock: ManualSessionClock = ManualSessionClock()) {
        self.caseSensitive = caseSensitive
        self.clock = clock
    }

    func suspendCoordination() -> CoordinationBarrier {
        let next = CoordinationBarrier()
        barrier = next
        return next
    }

    /// 之后所有协调读写都停在协调区外，直到放开。用来在等待期间插入别的操作，可以连续挂住多笔。
    func holdCoordination() { holding = true }

    func releaseCoordination() {
        holding = false
        let waiting = held
        held = []
        for entry in waiting { entry.resume.resume() }
    }

    var heldCount: Int { held.count }

    private func coordinate() async {
        await barrier?.enter()
        if holding { await withCheckedContinuation { held.append((UUID(), $0)) } }
    }

    /// 和真的一样：还停在协调区外就取消的，马上返回，轮不到它。
    private func coordinateCancellably() async throws {
        await barrier?.enter()
        if holding, !Task.isCancelled {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { held.append((id, $0)) }
            } onCancel: {
                Task { @MainActor in
                    guard let index = self.held.firstIndex(where: { $0.id == id }) else { return }
                    self.held.remove(at: index).resume.resume()
                }
            }
        }
        try Task.checkCancellation()
    }

    func history(at url: URL) -> [HistoryEntry] { histories[key(url)] ?? [] }

    func noteAdopted(_ text: String, at url: URL) { histories[key(url), default: []].append(.adopted(text)) }

    /// 别的程序或设备写进同一地址：立刻生效，再发文件变化通知。
    func writeExternally(_ text: String, at url: URL) { writeExternally(Data(text.utf8), at: url) }

    func writeExternally(_ data: Data, at url: URL) {
        commit(data, at: url)
        histories[key(url), default: []].append(.external(String(decoding: data, as: UTF8.self)))
        for observer in changeObservers { observer(url) }
    }

    /// 模拟保留原修改时间（同时间戳）的外部改写，默认不发通知。
    func writeExternallyPreservingTimestamp(_ text: String, at url: URL, notifies: Bool = false) {
        let existingDate = entries[key(url)]?.date ?? Date(timeIntervalSince1970: Double(revision))
        entries[key(url)] = Entry(url: url, data: Data(text.utf8), date: existingDate, placeholder: false)
        histories[key(url), default: []].append(.external(text))
        if notifies { for observer in changeObservers { observer(url) } }
    }

    func enqueueEvent(_ action: @escaping @MainActor () -> Void) {
        let times = deliveryDelays.isEmpty ? [0] : deliveryDelays.removeFirst()
        for delay in times { _ = clock.schedule(afterMilliseconds: delay) { action() } }
    }

    private func key(_ url: URL) -> String {
        let path = url.standardizedFileURL.path.precomposedStringWithCanonicalMapping
        return caseSensitive ? path : path.lowercased()
    }

    func sameFile(_ lhs: URL, _ rhs: URL) -> Bool { key(lhs) == key(rhs) }
    func isSameOrDescendant(_ candidate: URL, of ancestor: URL) -> Bool {
        sameFile(candidate, ancestor) || key(candidate).hasPrefix(key(ancestor) + "/")
    }

    func allURLs(under ancestor: URL) -> [URL] {
        entries.values.map(\.url).filter { isSameOrDescendant($0, of: ancestor) }
    }

    var inaccessibleParentURLs: Set<URL> = []

    /// 在拔着的盘上：看不见，也读不到、写不进。
    var unpluggedFolders: Set<String> = []
    private func isUnplugged(_ url: URL) -> Bool {
        unpluggedFolders.contains { isSameOrDescendant(url, of: URL(fileURLWithPath: $0)) }
    }

    func fileExists(at url: URL) -> Bool { entries[key(url)] != nil && !isUnplugged(url) }
    func isPlaceholder(at url: URL) -> Bool { entries[key(url)]?.placeholder == true }
    func isParentAccessible(for url: URL) -> Bool {
        let parent = key(url.deletingLastPathComponent())
        return !inaccessibleParentURLs.contains { key($0) == parent }
    }
    func data(at url: URL) -> Data? { entries[key(url)]?.data }
    func text(at url: URL) -> String? { entries[key(url)].flatMap { String(data: $0.data, encoding: .utf8) } }

    private func checkAccess(_ url: URL) throws {
        if !cloudAvailable, key(url).hasPrefix("/cloud/") { throw Failure.cloudUnavailable }
    }

    private func entry(at url: URL) throws -> Entry {
        try checkAccess(url)
        if let readFailure { throw readFailure }
        guard let entry = entries[key(url)], !isUnplugged(url) else { throw Failure.missing }
        return entry
    }

    func modificationDate(at url: URL) -> Date? { try? entry(at: url).date }

    private var readCounts: [String: Int] = [:]
    /// 协调着读了几次，系统文稿自己读的也算。
    func reads(at url: URL) -> Int { readCounts[key(url)] ?? 0 }

    func read(at url: URL, version: Bool = false) async throws -> SessionFileContents {
        readCounts[key(url), default: 0] += 1
        try await coordinateCancellably()
        let entry = try entry(at: url)
        if let contentFailure { throw contentFailure }
        guard !entry.placeholder else { throw Failure.notDownloaded }
        return SessionFileContents(data: entry.data, modDate: entry.date)
    }

    func install(_ text: String, at url: URL, placeholder: Bool = false) {
        install(Data(text.utf8), at: url, placeholder: placeholder)
    }

    func install(_ data: Data, at url: URL, placeholder: Bool = false) {
        commit(data, at: url, placeholder: placeholder)
        histories[key(url), default: []].append(.external(String(decoding: data, as: UTF8.self)))
    }

    private func commit(_ data: Data, at url: URL, placeholder: Bool = false) {
        revision += 1
        entries[key(url)] = Entry(url: url, data: data, date: Date(timeIntervalSince1970: Double(revision)), placeholder: placeholder)
    }

    private func checkWrite(_ data: Data, at url: URL) throws {
        try checkAccess(url)
        guard url.lastPathComponent.utf8.count <= 255 else { throw Failure.nameTooLong }
        if let writeFailure {
            if writeFailure == .interrupted { interruptedBytes = data.prefix(data.count / 2) }
            throw writeFailure
        }
    }

    func replace(_ data: Data, at url: URL, expecting fingerprint: Data? = nil, writerID: Int? = nil, canWrite: () -> Bool = { true }) async throws {
        originalAttempts += 1
        startWrite()
        defer { activeWrites -= 1 }
        await coordinate()
        if let fingerprint {
            let original = try entry(at: url)
            guard !original.placeholder else { throw Failure.notDownloaded }
            guard SessionBackup.digest(original.data) == fingerprint else { throw Failure.changed }
        }
        guard !Task.isCancelled, canWrite() else { throw Failure.permissionDenied }
        try checkWrite(data, at: url)
        if let old = entries[key(url)]?.data { overwritten.append(old) }
        commit(data, at: url)
        let written = String(decoding: data, as: UTF8.self)
        writeLog.append(WriteEvent(url: url, text: written, writerID: writerID))
        histories[key(url), default: []].append(.session(written))
        for observer in changeObservers { observer(url) }
    }

    func writeCopy(_ data: Data, in folder: URL, base: String, ext: String, createDirectory: Bool, guarding targetGuard: ConflictTarget?) async throws -> String {
        startWrite()
        defer { activeWrites -= 1 }
        var name = base + ext
        var suffix = 2
        while entries.keys.contains(where: { $0.lowercased() == key(folder.appendingPathComponent(name)).lowercased() }) {
            name = "\(base) \(suffix)\(ext)"
            suffix += 1
        }
        let target = folder.appendingPathComponent(name)
        await coordinate()
        guard targetGuard?.isCurrent != false else { throw Failure.changed }
        guard !fileExists(at: target) else { throw Failure.exists }
        try checkWrite(data, at: target)
        commit(data, at: target)
        copies.append(target)
        return name
    }

    func removeSilently(at url: URL) {
        entries.removeValue(forKey: key(url))
    }

    func deleteExternally(at url: URL) throws {
        try checkAccess(url)
        guard entries.removeValue(forKey: key(url)) != nil else { throw Failure.missing }
        for observer in deletionObservers { observer(url) }
    }

    func move(from source: URL, to target: URL) async throws {
        await coordinate()
        try checkAccess(source)
        try checkAccess(target)
        if let moveFailure { throw moveFailure }
        guard let item = entries[key(source)] else { throw Failure.missing }
        guard sameFile(source, target) || !fileExists(at: target) else { throw Failure.exists }
        entries.removeValue(forKey: key(source))
        entries[key(target)] = Entry(url: target, data: item.data, date: item.date, placeholder: item.placeholder)
        for observer in moveObservers { observer(source, target) }
    }
}

/// 给会话池提供与App相同的两类查询。重扫之前，目标即使还不在索引里也能推得物理地址。
extension MemoryFileSystem: SessionWorkspace {
    private static let folders: [WorkspaceScope: String] = [.local: "/local/", .iCloud: "/cloud/", .external: "/external/"]

    var externalNames: ExternalFolderNames { ExternalFolderNames([:]) }

    func candidateFileAddress(for path: WorkspacePath) -> URL? {
        Self.folders[path.scope].map { URL(fileURLWithPath: $0 + path.shown.inner) }
    }

    func url(for path: WorkspacePath) -> URL? {
        guard let address = candidateFileAddress(for: path), fileExists(at: address) else { return nil }
        return address
    }

    func hasPhysicalEntry(at path: WorkspacePath) -> Bool { url(for: path) != nil }

    func existingLogicalPath(forFileURL url: URL, incoming: Bool) -> WorkspacePath? {
        guard fileExists(at: url), let (scope, folder) = Self.folders.first(where: { url.path.hasPrefix($0.value) }) else { return nil }
        return WorkspacePath(test: scope.prefix + url.path.dropFirst(folder.count))
    }
}
