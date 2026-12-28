// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 记账的安全作用域和书签（几个外部文件夹的测试共用），交给 `WorkspaceStore` 顶替系统调用。
/// 系统的开始、结束访问从外面数不出来，配没配上看不到（iOS 27.3 模拟器上实测：App 临时目录下的文件夹，
/// 直接开始访问和经书签解析以后开始访问都返回 true，所以配对的代码走得到，只是没法核对）。这里：
///   · 开始访问一律成功（除非用 `denyAccess` 指定某个文件夹拿不到），每个地址记着开始了几次还没结束；
///   · 结束一个没在访问的地址，记成一条对不上账（`violations`）；
///   · 书签照常用系统的做、用系统的解析（临时目录也做得出来），另外可以让某个文件夹做不出书签、
///     让已经做出的书签作废、让下一次解析报「过期」。系统给同一个文件夹先后做的书签逐字节一样（模拟器上实测），
///     这里给每一份后面缀一个序号，分得清存下来的是哪一次做的（`lastResolvedBookmark`）。
/// 同一个账本交给先后建的几个 `WorkspaceStore`，相当于同一台设备上退出 App 再打开。
final class FolderAccessLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var active: [String: Int] = [:]
    private var starts: [String: Int] = [:]
    private var interruptions: [String: Int] = [:]
    private var problems: [String] = []
    private var made: [String: Int] = [:]
    /// 交出去的每一份书签（缀了序号的）：给哪个文件夹做的、是它的第几份、系统做出来的原样
    private var issued: [Data: (folder: String, number: Int, payload: Data)] = [:]
    private var issuedCount = 0
    private var lastResolved: [String: Int] = [:]
    private var revoked: Set<Data> = []
    private var denied: Set<String> = []
    private var unbookmarkable: Set<String> = []
    private var unresolvable: Set<String> = []
    private var staleOnce: Set<String> = []

    /// 交给 `WorkspaceStore(securityScope:)`。
    var system: SecurityScopeSystem {
        SecurityScopeSystem(
            startAccessing: { [self] url in start(url) },
            stopAccessing: { [self] url in stop(url) },
            makeBookmark: { [self] url in try makeBookmark(url) },
            resolveBookmark: { [self] data in try resolveBookmark(data) }
        )
    }

    // MARK: - 查账

    /// 这个文件夹现在开始了几次访问还没结束。
    func activeCount(_ url: URL) -> Int {
        lock.withLock { active[Self.key(url)] ?? 0 }
    }

    /// 对这个文件夹开始过几次访问。停下又重新开始，光看还没结束的次数看不出来。
    func startCount(_ url: URL) -> Int {
        lock.withLock { starts[Self.key(url)] ?? 0 }
    }

    /// 这个文件夹的访问断过几次：最后一次访问也结束了，这时里面的文件读写不了。
    func interruptionCount(_ url: URL) -> Int {
        lock.withLock { interruptions[Self.key(url)] ?? 0 }
    }

    /// 所有还没结束的访问，按文件夹名（不是整条路径）记，方便写断言。
    var activeFolders: [String: Int] {
        lock.withLock {
            var result: [String: Int] = [:]
            for (path, count) in active where count != 0 {
                result[URL(filePath: path).lastPathComponent, default: 0] += count
            }
            return result
        }
    }

    /// 对不上账的地方：结束了一个没在访问的地址。
    var violations: [String] { lock.withLock { problems } }

    /// 给这个文件夹做过几次书签。
    func bookmarksMade(for url: URL) -> Int {
        lock.withLock { made[Self.key(url)] ?? 0 }
    }

    /// 最近一次解析成功的，是给这个文件夹做的第几份书签（从 1 数起）。用来看存下来的是不是新做的那一份。
    func lastResolvedBookmark(for url: URL) -> Int? {
        lock.withLock { lastResolved[Self.key(url)] }
    }

    // MARK: - 让某个文件夹出状况

    /// 这个文件夹拿不到安全作用域（开始访问返回 false）。
    func denyAccess(to url: URL) {
        lock.withLock { _ = denied.insert(Self.key(url)) }
    }

    /// 这个文件夹做不出书签。
    func failBookmarkCreation(for url: URL, _ fails: Bool = true) {
        lock.withLock {
            if fails { unbookmarkable.insert(Self.key(url)) } else { unbookmarkable.remove(Self.key(url)) }
        }
    }

    /// 给这个文件夹做出来的书签都解析不回来（做的时候不报错）。
    func failBookmarkResolution(for url: URL, _ fails: Bool = true) {
        lock.withLock {
            if fails { unresolvable.insert(Self.key(url)) } else { unresolvable.remove(Self.key(url)) }
        }
    }

    /// 已经给这个文件夹做出的书签作废（以后再做的不受影响）：当作系统收回了授权，等用户重新选。
    func revokeBookmarks(for url: URL) {
        let folder = Self.key(url)
        lock.withLock {
            for (data, entry) in issued where entry.folder == folder {
                revoked.insert(data)
            }
        }
    }

    /// 这个文件夹的书签下一次解析时报「过期」（只报一次）。
    func reportStaleOnce(for url: URL) {
        lock.withLock { _ = staleOnce.insert(Self.key(url)) }
    }

    // MARK: - 四个调用

    private func start(_ url: URL) -> Bool {
        let folder = Self.key(url)
        return lock.withLock {
            if denied.contains(folder) { return false }
            active[folder, default: 0] += 1
            starts[folder, default: 0] += 1
            return true
        }
    }

    private func stop(_ url: URL) {
        let folder = Self.key(url)
        lock.withLock {
            guard let count = active[folder], count > 0 else {
                problems.append("结束了没在访问的地址：\(folder)")
                return
            }
            active[folder] = count - 1
            if count == 1 { interruptions[folder, default: 0] += 1 }
        }
    }

    private func makeBookmark(_ url: URL) throws -> Data {
        let folder = Self.key(url)
        if lock.withLock({ unbookmarkable.contains(folder) }) {
            throw CocoaError(.fileWriteNoPermission)
        }
        let payload = try SecurityScopeSystem.live.makeBookmark(url)
        return lock.withLock {
            made[folder, default: 0] += 1
            issuedCount += 1
            var data = payload
            withUnsafeBytes(of: UInt64(issuedCount).bigEndian) { data.append(contentsOf: $0) }
            issued[data] = (folder, made[folder] ?? 0, payload)
            return data
        }
    }

    private func resolveBookmark(_ data: Data) throws -> (url: URL, isStale: Bool) {
        let (entry, isBlocked) = lock.withLock {
            let entry = issued[data]
            return (entry, revoked.contains(data) || entry.map { unresolvable.contains($0.folder) } == true)
        }
        if isBlocked {
            throw CocoaError(.fileNoSuchFile)
        }
        // 不是这个账本交出去的（没有序号）就原样交给系统
        let resolved = try SecurityScopeSystem.live.resolveBookmark(entry?.payload ?? data)
        let reportStale = lock.withLock {
            if let entry { lastResolved[entry.folder] = entry.number }
            return staleOnce.remove(Self.key(resolved.url)) != nil
        }
        return (resolved.url, resolved.isStale || reportStale)
    }

    /// 同一个文件夹的几种写法（带不带末尾的斜杠、经不经过符号链接）记在同一个键上。
    private static func key(_ url: URL) -> String {
        var path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

/// 外部文件夹的用例共用的环境：全新的文稿目录、偏好和账本，测试不碰模拟器里用户的文稿。
struct FolderEnvironment {
    let root: URL
    let documents: URL
    let defaults: MemoryDefaults
    let ledger = FolderAccessLedger()
}

extension WorkspaceStore {
    /// 列表里各个外部文件夹叫什么，按先后。是哪一个看编号、路径。
    var externalFolderNames: [String] { workspaces.filter(\.isExternalBookmark).map(\.displayName) }

    /// 列表里这一行的附件设置。
    func assetFolderSetting(for record: WorkspaceRecord) -> AssetFolderSetting { assetFolderSetting(at: record.path) }
    func setAssetFolderSetting(_ setting: AssetFolderSetting, for record: WorkspaceRecord) { setAssetFolderSetting(setting, at: record.path) }

    /// 从现在起报给上层的：移除了哪些，哪些并到了哪里。只给没有接共享层的用。
    func recordExternalFolderChanges() -> ExternalFolderChangeLog {
        let log = ExternalFolderChangeLog()
        onIndexApplied = { changes in
            log.removed += changes.removed
            log.merged.merge(changes.merged) { $1 }
        }
        return log
    }
}

@MainActor
final class ExternalFolderChangeLog {
    fileprivate(set) var removed: [WorkspacePath] = []
    fileprivate(set) var merged: [WorkspacePath: WorkspacePath] = [:]
}

extension XCTestCase {
    @MainActor @nonobjc
    func makeFolderEnvironment() throws -> FolderEnvironment {
        let (root, defaults) = makeIsolatedStorage()
        let documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        return FolderEnvironment(root: root, documents: documents, defaults: defaults)
    }

    /// 在环境的临时目录下建一个文件夹，`files` 是文件名和内容。
    @MainActor @nonobjc @discardableResult
    func makeFolder(_ env: FolderEnvironment, _ path: String, _ files: [String: String]) throws -> URL {
        let folder = env.root.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        return folder
    }

    /// 照选择器交回一个文件夹那样挂上它，等挂好。
    @MainActor @nonobjc
    func pick(_ url: URL, in window: WindowModel) async throws {
        window.revealTarget = nil
        window.pendingErrorAlert = nil
        window.mountFolder(url: url, replacingWorkspaceID: nil)
        try await waitUntil { window.revealTarget != nil || window.pendingErrorAlert != nil }
        XCTAssertNil(window.pendingErrorAlert, window.pendingErrorAlert?.message ?? "")
    }
}
