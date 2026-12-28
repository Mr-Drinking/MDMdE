// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 几个窗口同时打开、重选、移除外部文件夹，外面同时在改名、删除、收回授权，中间还退出再打开。随机地来，每一步以后核对：
///   · 行没有凭空没掉，访问配对、每行一次、能用的没有断过；编号没有用过第二次；
///   · 名字没有重的，没重新选的一个都不变；
///   · 行还在，标签页、收藏的路径一个字都不变；并掉的跟到留下的那一行，移除了的不指到别的文件夹；
///   · 好好的稿不断开、存得进，字不写进别人的文件夹；那一行换了地方，不还连着老地方；列表里有的打得开。
/// 引用按行和文件夹身份（里面的 `.mark`）记账，不看路径。出错时按种子重放：`TEST_RUNNER_MDMDE_FOLDER_SEED`、
/// `TEST_RUNNER_MDMDE_FOLDER_SEQUENCES`。
@MainActor
final class ExternalFolderSequenceTests: XCTestCase {
    func testRandomOverlappingSequences() async throws {
        let variables = ProcessInfo.processInfo.environment
        let first = variables["MDMDE_FOLDER_SEED"].flatMap(UInt64.init) ?? 1
        let count = variables["MDMDE_FOLDER_SEQUENCES"].flatMap(UInt64.init) ?? 30
        for seed in first..<(first + count) {
            let run = try FolderRun(seed: seed)
            let problem = try await run.play(steps: 10)
            run.cleanUp()
            if let problem { XCTFail("种子 \(seed)：\(problem)\n\(run.log.joined(separator: "\n"))") }
        }
    }
}

@MainActor
private final class FolderRun {
    private struct Folder { var url: URL?; var past: [URL]; let mark: String }
    private struct Ref { let isTab: Bool; let key: String; let file: String; var row: UUID; var mark: String }
    private struct Launched { let text: String; var removes: UUID?; var reauth: (row: UUID, folder: Int)?; var picks: Int?; let isDone: () -> Bool }

    private(set) var log: [String] = []
    private var random: SplitMix
    private let suite = "mdmde.folderSequence.\(UUID().uuidString)"
    private let root: URL, documents: URL, defaults: UserDefaults
    private let ledger = FolderAccessLedger()
    private var store: WorkspaceStore!
    private var shared: SharedAppStore!
    private var windows: [WindowModel] = []
    private var folders: [Folder] = []
    private var refs: [Ref] = []
    /// 上一步以后各行叫什么，和用过、已经不在表里的编号。
    private var names: [UUID: String] = [:]
    private var retired: Set<UUID> = []
    private var typed = 0
    private var leftover = 0
    private var blocked: Set<Int> = []
    /// 走的时候就看出来的问题。
    private var problem: String?

    init(seed: UInt64) throws {
        random = SplitMix(state: seed)
        root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        documents = root.appending(path: "Documents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        defaults = MemoryDefaults()
        for p in ["一", "二", "三"] { _ = try addFolder(at: address(p, "资料")) }
        _ = try addFolder(at: address("一", "笔记"))
        open()
    }

    func cleanUp() {
        windows = []; shared = nil; store = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func address(_ parent: String, _ name: String) -> URL {
        root.appending(path: "外面/\(parent)/\(name)", directoryHint: .isDirectory)
    }
    private func pick<T>(_ list: [T]) -> T? { list.isEmpty ? nil : list[Int(random.next() % UInt64(list.count))] }
    private func chance(_ percent: UInt64) -> Bool { random.next() % 100 < percent }
    private func short(_ url: URL?) -> String { url.map { $0.pathComponents.suffix(2).joined(separator: "/") } ?? "无" }

    private func addFolder(at url: URL) throws -> Int {
        let mark = "F\(folders.count)"
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try mark.write(to: url.appending(path: ".mark"), atomically: true, encoding: .utf8)
        for f in ["稿.md", "净.md"] { try "# \(mark) \(f)\n".write(to: url.appending(path: f), atomically: true, encoding: .utf8) }
        if folders.count == 3 { for i in 0..<250 { try Data().write(to: url.appending(path: "多\(i).md")) } }
        folders.append(Folder(url: url, past: [url], mark: mark))
        return folders.count - 1
    }

    private func open() {
        store = WorkspaceStore(
            defaults: defaults, documentsDirectoryURL: documents, localDeviceName: "iPhone",
            trashItem: { try FileManager.default.removeItem(at: $0) }, securityScope: ledger.system
        )
        shared = SharedAppStore(store: store, defaults: defaults, backupDirectory: root.appending(path: "Backups", directoryHint: .isDirectory))
        windows = [WindowModel(shared: shared, isPrimaryWindow: true)] + (0..<3).map { _ in WindowModel(shared: shared, isPrimaryWindow: false) }
    }

    // MARK: 看现在的样子

    private var rows: [WorkspaceRecord] { store.workspaces.filter(\.isExternalBookmark) }
    private func mounted() -> [UUID] {
        guard let data = defaults.data(forKey: "mdmde_mountedFolderBookmarks_v1"),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) }
    }
    private func mark(at url: URL?) -> String? { url.flatMap { try? String(contentsOf: $0.appending(path: ".mark"), encoding: .utf8) } }
    private func mark(ofPath path: WorkspacePath) -> String? { store.url(for: path).flatMap { mark(at: $0.deletingLastPathComponent()) } }
    private func favoritePath(_ key: String) -> WorkspacePath? {
        guard case .entries(let list) = FavoriteEntryStorage.decode(defaults.data(forKey: "mdmde_favoriteEntries_v2")),
              let e = list.first(where: { "\($0.addedAt)" == key }), case .workspace(let p) = e.location else { return nil }
        return p
    }
    private func path(of ref: Ref) -> WorkspacePath? {
        ref.isTab ? windows[0].tabs.first { $0.id.uuidString == ref.key }?.documentPath : favoritePath(ref.key)
    }

    // MARK: 走

    func play(steps: Int) async throws -> String? {
        for step in 0..<steps {
            let busy = rows.filter { row in row.rootURL.map { FileManager.default.fileExists(atPath: $0.path) } == true }
                .map { ($0.id, $0.rootURL!, ledger.interruptionCount($0.rootURL!), mark(at: $0.rootURL)) }
            var ops: [Launched] = []
            var relaunched = false
            let n = step < 3 ? 1 : [1, 1, 2, 2, 3][Int(random.next() % 5)]
            var free = Array(windows.dropFirst())
            for i in 0..<n {
                if i > 0 {
                    switch random.next() % 4 {
                    case 0: break
                    case 1: for _ in 0..<(random.next() % 6) { await Task.yield() }
                    default: try await Task.sleep(for: .microseconds(Int(random.next() % 6000)))
                    }
                }
                if let op = try await launch(step: step, alone: n == 1, window: free.removeFirst()) { ops.append(op); log.append((i > 0 ? "＋同时 " : "") + op.text) }
                else if n == 1, chance(35), step > 2 { free = []; try await relaunch(); relaunched = true; log.append("退出再打开") }
            }
            let deadline = Date().addingTimeInterval(2)
            while !ops.allSatisfy({ $0.isDone() }), Date() < deadline { try await Task.sleep(for: .milliseconds(2)) }
            let unfinished = ops.filter { !$0.isDone() }.map(\.text)
            for _ in 0..<2 {
                await store.rescanAllWorkspacesAsync()
                for _ in 0..<12 { await Task.yield() }
            }
            log.append("  → " + rows.map { "\($0.displayName)=\($0.bookmarkNeedsReauth ? "待授权" : mark(at: $0.rootURL) ?? "空")" }.joined(separator: "，"))
            if let problem { return problem }
            if let problem = await check(ops, busy: relaunched ? [] : busy) { return problem }
            if !unfinished.isEmpty { return "没做成也没提示：\(unfinished)" }
        }
        return nil
    }

    private func relaunch() async throws {
        windows[0].handleSceneDidEnterBackground()
        await shared.sessions.flushAllSaves()
        windows = []; shared = nil; store = nil
        for _ in 0..<500 where !ledger.activeFolders.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
        leftover = ledger.activeFolders.values.reduce(0, +)
        if leftover > 0 { log.append("退出后还占着 \(ledger.activeFolders)") }
        open()
    }

    private func launch(step: Int, alone: Bool, window w: WindowModel) async throws -> Launched? {
        w.revealTarget = nil; w.pendingErrorAlert = nil
        let mountDone = { w.revealTarget != nil || w.pendingErrorAlert != nil }
        let alive = folders.indices.filter { folders[$0].url != nil }
        let roll = step < 3 ? 0 : random.next() % 100
        switch roll {
        case 0..<24:
            guard let f = pick(alive) else { return nil }
            w.mountFolder(url: folders[f].url!, replacingWorkspaceID: nil)
            return Launched(text: "打开 \(folders[f].mark) \(short(folders[f].url))", picks: f, isDone: mountDone)
        case 24..<34:
            guard let f = pick(alive), let row = pick(rows.filter { $0.bookmarkNeedsReauth }) else { return nil }
            w.mountFolder(url: folders[f].url!, replacingWorkspaceID: row.id)
            return Launched(text: "替 \(row.displayName) 重新选 \(folders[f].mark) \(short(folders[f].url))", reauth: (row.id, f), picks: f, isDone: mountDone)
        case 34..<48:
            guard let row = pick(rows) else { return nil }
            w.removeWorkspace(at: row.path)
            return Launched(text: "移除 \(row.displayName)", removes: row.id, isDone: { [weak self] in
                w.pendingErrorAlert != nil || self?.mounted().contains(row.id) == false
            })
        case 48..<62:
            guard let f = pick(alive), let p = pick(["一", "二", "三"]), let name = pick(["资料", "资料", "笔记", "资料旧"]) else { return nil }
            let old = folders[f].url!, new = address(p, name)
            guard !FileManager.default.fileExists(atPath: new.path) else { return nil }
            let coordinated = chance(70)
            if coordinated { try await Self.move(old, to: new) } else { try FileManager.default.moveItem(at: old, to: new) }
            folders[f].url = new; folders[f].past.append(new)
            return Launched(text: "外面\(coordinated ? "协调" : "")改名 \(folders[f].mark) \(short(old))→\(short(new))", isDone: { true })
        case 62..<69:
            let gone = folders.flatMap(\.past).filter { !FileManager.default.fileExists(atPath: $0.path) }
            guard folders.count < 8, let url = pick(gone) else { return nil }
            let f = try addFolder(at: url)
            return Launched(text: "原址来了新文件夹 \(folders[f].mark) \(short(url))", isDone: { true })
        case 69..<72:
            guard let f = pick(alive), alive.count > 3 else { return nil }
            let url = folders[f].url!
            try FileManager.default.removeItem(at: url)
            folders[f].url = nil
            return Launched(text: "外面删了 \(folders[f].mark) \(short(url))", isDone: { true })
        case 72..<78:
            guard let f = pick(Array(folders.indices)) else { return nil }
            for url in folders[f].past { ledger.revokeBookmarks(for: url) }
            return Launched(text: "收回书签 \(folders[f].past.map { short($0) })", isDone: { true })
        case 78..<90:
            guard let row = pick(rows.filter { !$0.bookmarkNeedsReauth }), let file = pick(["稿.md", "净.md"]), let m = mark(at: row.rootURL) else { return nil }
            let path = row.path.appending(file)
            guard store.isFile(path) else { return nil }
            if chance(50) {
                windows[0].openFile(path, inNewTab: true)
                let tab = windows[0].selectedID
                guard windows[0].currentDocument == path else { return nil }
                let session = windows[0].documentSession(for: path, tabID: tab)
                if session == nil, alone { problem = "列表里有 \(store.shown(path).address)，却打不开" }
                refs.append(Ref(isTab: true, key: tab.uuidString, file: file, row: row.id, mark: m))
                return Launched(text: "打开文稿 \(store.shown(path).address)（\(m)）", isDone: { session?.isLoaded != false || session?.loadError != nil || session?.isClosed == true })
            }
            guard !windows[0].favorites.contains(path) else { return nil }
            windows[0].toggleFavorite(path)
            guard case .entries(let list) = FavoriteEntryStorage.decode(defaults.data(forKey: "mdmde_favoriteEntries_v2")),
                  let e = list.first(where: { $0.location == .workspace(path) }) else { return nil }
            refs.append(Ref(isTab: false, key: "\(e.addedAt)", file: file, row: row.id, mark: m))
            return Launched(text: "收藏 \(store.shown(path).address)（\(m)）", isDone: { true })
        case 90..<95:
            for ref in refs where ref.isTab {
                guard let tab = windows[0].tabs.first(where: { $0.id.uuidString == ref.key }), let s = windows[0].existingSession(for: tab),
                      s.isLoaded, s.canEdit, s.originalURL.deletingLastPathComponent().path == folders.first(where: { $0.mark == ref.mark })?.url?.path else { continue }
                typed += 1
                s.applyExternalBatchReplacement("\(ref.mark) 字\(typed)")
            }
            return Launched(text: "各页打字", isDone: { true })
        case 95:
            guard let f = pick(alive), chance(50) else { return nil }
            let old = folders[f].url!, new = documents.appending(path: old.lastPathComponent, directoryHint: .isDirectory)
            guard !FileManager.default.fileExists(atPath: new.path) else { return nil }
            try await Self.move(old, to: new)
            folders[f].url = new; folders[f].past.append(new)
            return Launched(text: "外面挪进斟酌 \(folders[f].mark) \(short(old))", isDone: { true })
        case 96, 97:
            guard let f = pick(Array(folders.indices)) else { return nil }
            let fails = !blocked.contains(f)
            if fails { blocked.insert(f) } else { blocked.remove(f) }
            for url in folders[f].past { ledger.failBookmarkResolution(for: url, fails) }
            return Launched(text: "\(folders[f].mark) 的书签\(fails ? "暂时解析不出" : "又解析得出")", isDone: { true })
        default:
            let box = Flag()
            Task { [shared] in await shared!.rescanAndCheckExternalModifications(); box.done = true }
            return Launched(text: "回前台重扫", isDone: { box.done })
        }
    }

    // MARK: 核对

    private func check(_ ops: [Launched], busy: [(UUID, URL, Int, String?)]) async -> String? {
        let table = Set(mounted())
        let removed = Set(ops.compactMap(\.removes))
        // 行没有凭空没掉的
        let reauthed = Set(ops.compactMap { $0.reauth?.row })
        // 编号、名字
        let picked = Set(ops.compactMap(\.picks).map { folders[$0].mark })
        for row in rows {
            if retired.contains(row.id) { return "编号用了第二次：\(row.displayName)" }
            guard let name = names[row.id], name != row.displayName, !reauthed.contains(row.id), mark(at: row.rootURL).map(picked.contains) != true else { continue }
            return "没重新选，名字却变了：\(name)→\(row.displayName)"
        }
        if Set(rows.map { $0.displayName.lowercased() }).count != rows.count { return "名字重了：\(rows.map(\.displayName))" }
        for row in rows { names[row.id] = row.displayName }
        retired.formUnion(Set(names.keys).subtracting(table))
        names = names.filter { table.contains($0.key) }
        for (id, url, _, m) in busy where !table.contains(id) && !removed.contains(id) && !reauthed.contains(id) {
            return "凭空没了一行：\(short(url))（\(m ?? "空")）没人移除它"
        }
        for ref in refs where !table.contains(ref.row) && !removed.contains(ref.row) && !reauthed.contains(ref.row) {
            return "凭空没了一行：\(ref.mark) 的那一行没人移除它"
        }
        // 引用
        var kept: [Ref] = []
        for var ref in refs {
            let now = path(of: ref), what = "\(ref.isTab ? "标签页" : "收藏") \(ref.mark)/\(ref.file)"
            if let row = rows.first(where: { $0.id == ref.row }) {
                guard let now else { return "引用没了：\(what)，它的行还在，叫 \(row.displayName)" }
                if now != row.path.appending(ref.file) { return "行还在，引用却变了：\(what) 记着 \(store.shown(now).address)（\(mark(ofPath: now) ?? "打不开")），它的行叫 \(row.displayName)" }
                // 行换了文件夹（重新授权到别处、原址来了新的）是定好的规则：先认地址
                if let m = mark(at: row.rootURL), m != ref.mark { ref.mark = m }
                if let m = mark(ofPath: now), m != ref.mark { return "引用指到别人：\(what) 指着 \(m)" }
                kept.append(ref)
            } else if table.contains(ref.row) {
                if let now, let m = mark(ofPath: now), m != ref.mark { return "没列出来的行，引用指到别人：\(what) 记着 \(store.shown(now).address)，那是 \(m)" }
                if now != nil { kept.append(ref) }
            } else {
                guard let now else { continue }
                // 并进了另一行，或者移除以后又重新选了一次
                let targets = ops.compactMap { $0.reauth?.row == ref.row ? folders[$0.reauth!.folder].mark : nil }
                if let row = rows.first(where: { now == "\($0.path)/\(ref.file)" }), let m = mark(at: row.rootURL), targets.contains(m) || m == ref.mark {
                    ref.row = row.id; ref.mark = m; kept.append(ref)
                    continue
                }
                if let m = mark(ofPath: now) { return "移除以后引用指到别人：\(what) 记着 \(store.shown(now).address)，那是 \(m)" }
                if !ref.isTab { return "移除以后收藏没清：\(what) 记着 \(now.stored)" }
            }
        }
        refs = kept
        // 访问：配对、每行一次、能用的没断过
        if let v = ledger.violations.first { return "访问没配对：\(v)" }
        let listed = rows
        if Set(listed.map(\.id)) == table {
            let expected = listed.filter { $0.rootURL != nil }.count
            // 移除时正在扫的那一次，扫完才放掉它拿着的访问
            for _ in 0..<200 where ledger.activeFolders.values.reduce(0, +) != expected + leftover {
                try? await Task.sleep(for: .milliseconds(5))
            }
            let active = ledger.activeFolders.values.reduce(0, +)
            if active != expected + leftover { return "占着的访问数不对：\(ledger.activeFolders)，该有 \(expected) 次" }
        }
        for (id, url, interruptions, m) in busy {
            guard let row = listed.first(where: { $0.id == id }), row.rootURL?.path == url.path, mark(at: url) == m,
                  !reauthed.contains(id) else { continue }
            if ledger.interruptionCount(url) != interruptions { return "能用的行访问断过：\(row.displayName)" }
        }
        // 开着的会话：原件没动过的不能断开，字不能写进别人的文件夹
        for ref in refs where ref.isTab {
            guard let tab = windows[0].tabs.first(where: { $0.id.uuidString == ref.key }), let s = windows[0].existingSession(for: tab),
                  s.isLoaded else { continue }
            let home = s.originalURL.deletingLastPathComponent()
            if !s.isDetached, !s.isPendingExternalMoveDetach, let root = rows.first(where: { $0.id == ref.row })?.rootURL,
               !WorkspaceStore.sameFile(home, root) { return "\(ref.mark)/\(ref.file)没断开，还连着老地方 \(short(home))，那一行现在在 \(short(root))" }
            let still = mark(at: home) == ref.mark && folders.first { $0.mark == ref.mark }?.past.last?.path == home.path
            let neverMoved = folders.first { $0.mark == ref.mark }?.past.count == 1
            if still, neverMoved, s.isDetached { return "好好的稿断开了：\(ref.mark)/\(ref.file)，页面叫 \(tab.documentPath.map { store.shown($0).address } ?? "")" }
            if still, neverMoved, rows.contains(where: { $0.id == ref.row && !$0.bookmarkNeedsReauth }), s.hasUnsavedChanges {
                var saved = await s.flushSaveIfNeeded()
                for _ in 0..<100 where !saved { try? await Task.sleep(for: .milliseconds(5)); saved = await s.flushSaveIfNeeded() }
                // 原址上换了文件夹，里面是另一篇：进冲突，等用户选，不直接盖掉
                if !saved, !s.hasExternalConflict {
                    return "好好的稿存不进：\(ref.mark)/\(ref.file)，断开=\(s.isDetached) 核对中=\(s.isCheckingExternalRemoval)"
                }
            }
        }
        for f in folders {
            guard let url = f.url else { continue }
            for file in ["稿.md", "净.md"] {
                if let t = try? String(contentsOf: url.appending(path: file), encoding: .utf8), !t.contains(f.mark) { return "字写进了别人的文件夹：\(f.mark)/\(file) 里是 \(t)" }
            }
        }
        return nil
    }

    private static func move(_ from: URL, to: URL) async throws {
        try await Task.detached {
            var e1: NSError?, e2: Error?
            let c = NSFileCoordinator()
            c.coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forReplacing, error: &e1) { a, b in
                do { try FileManager.default.moveItem(at: a, to: b); c.item(at: a, didMoveTo: b) } catch { e2 = error }
            }
            if let e = e1 ?? e2 { throw e }
        }.value
    }
}

@MainActor private final class Flag { var done = false }
