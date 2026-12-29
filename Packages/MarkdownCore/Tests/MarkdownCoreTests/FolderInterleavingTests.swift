// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

/// 外部文件夹换了地方、两行并成一行的时候，保存、关页、冲突处理、另存、贴图、移除（中途也可能取消）都可能还在途中，外面同时改名、改文件、拔插盘。
/// `FolderRelocationTests.testRandomRelocations` 每一步都等做完，这里不等。每组让进程没两次（途中一次、收尾一次），只凭磁盘和备份重开。
/// 重放：`MDMDE_FOLDER_INTERLEAVING_SEED`，加量：`MDMDE_FOLDER_INTERLEAVING_SEQUENCES`。
@available(macOS 15, iOS 18, *)
@MainActor
final class FolderInterleavingTests: XCTestCase {
    func testRandomInterleavings() async throws {
        for seed in SequenceRun.seeds("FOLDER_INTERLEAVING") {
            let simulation = Simulation(seed: seed)
            if let violation = await simulation.run() { return XCTFail(simulation.log.failure(violation)) }
        }
    }
}

// MARK: - 三个文件夹和开着的页

/// 三个文件夹，各有两篇同名文稿。正文以文件夹的编号开头，写错了地方看得出来。
@available(macOS 15, iOS 18, *)
@MainActor
private final class World {
    /// 光标位置里记着是哪个文件夹的稿，看快照有没有跟错；贴图可以停在途中。
    final class Session: WatchedSession {
        var mark = 0
        var attachment: Task<Void, Never>?
        override func viewportSnapshot(for windowID: UUID? = nil) -> SavedViewportSnapshot {
            SavedViewportSnapshot(caretOffset: mark)
        }
        override func waitForAttachments() async { await attachment?.value }
    }

    /// 一个标签页。
    final class Page {
        let session: Session
        /// 在哪个文件夹那一行里，并过去以后是留下的那一行，移除以后为空。
        var folder: Int?
        /// 打开的是谁的文件。
        var owner: String
        /// 最后打进去的字，用户放弃了就为空。
        var typed: String?
        var isOpen = true, isClosing = false
        /// 原件真的被动过（搬走、删掉、换掉，或者列表里那一行改指别处）。没有的话不该断开。
        var isDisturbed = false

        init(_ session: Session, folder: Int, owner: String) {
            self.session = session
            self.folder = folder
            self.owner = owner
        }
    }

    struct Folder {
        let id: Int
        /// 真正所在的目录。
        var address: String
        /// 列表记着的目录：外面改名以后还是旧的，重选、按书签接回来才跟上。
        var listed: String
        var isMounted = true
        /// 并进来过的文件夹：它们的稿看到哪儿，也跟到了这一行里。
        var absorbed: Set<Int> = []
    }

    let clock = ManualSessionClock()
    let files: MemoryFileSystem
    let list: MemoryFolders
    let disk = MemoryBackups()
    private(set) lazy var backups = SessionBackups(storage: disk)
    private(set) var pool: SessionPool<Session>!
    private(set) var snapshots: [WorkspacePath: SavedViewportSnapshot] = [:]
    var folders = (0..<3).map { Folder(id: $0, address: "/外/\($0)/资料", listed: "/外/\($0)/资料") }
    /// 列表里现在有哪几行，和会话、标签页跟到了哪一次的。中间隔着一段。
    private(set) var rows: [Int: WorkspacePath] = [:]
    private(set) var followed: [Int: WorkspacePath] = [:]
    /// 并掉了、会话还没跟上的：没有了的那一行 → 留下的。
    private var merged: [WorkspacePath: WorkspacePath] = [:]
    /// 地址上现在是谁的文件。
    var owners: [String: String] = [:]
    private(set) var pages: [Page] = []
    /// 系统文稿的编号 → 用它的那一页。
    private(set) var writers: [Int: Page] = [:]
    private let channel = FileChangeChannel()

    init(using random: inout SeededGenerator) {
        files = MemoryFileSystem(clock: clock)
        list = MemoryFolders(files: files)
        for folder in folders {
            for name in ["稿.md", "注.md"] { install("\(folder.id):原文\n", at: folder.address + "/" + name, owner: "\(folder.id)") }
            rows[folder.id] = WorkspacePath(externalFolder: UUID(using: &random))
        }
        relist(publishes: false)
        followed = rows
        makePool()
    }

    /// 那一刻进程没了，重开：只有磁盘上的文件、备份和列表。
    init(relaunching old: World) {
        files = MemoryFileSystem(clock: clock)
        list = MemoryFolders(files: files)
        folders = old.folders
        list.roots = old.list.roots
        disk.drafts = old.disk.drafts
        for (path, owner) in old.owners {
            if let text = old.files.text(at: URL(fileURLWithPath: path)) { install(text, at: path, owner: owner) }
        }
        makePool()
    }

    private func makePool() {
        pool = SessionPool(workspace: list, files: files, backups: backups, fileChanges: channel) { [weak self] in self?.snapshots = $0 }
        pool.isWorkspaceInaccessible = { [list] in list.isInaccessible($0) }
        pool.backupOrigin = { [weak self] _, url in BackupOrigin(url: url, fileID: self?.owners[url.path]) }
    }

    func install(_ text: String, at path: String, owner: String) {
        owners[path] = owner
        files.install(text, at: URL(fileURLWithPath: path))
    }

    /// 列表换上新的一份，会话还没跟。
    func relist(publishes: Bool = true) {
        list.roots = [:]
        for folder in folders {
            if folder.isMounted, let row = rows[folder.id] { list.roots[row] = folder.listed } else { rows[folder.id] = nil }
        }
        for page in pages {
            let folder = folders.first { $0.id == page.folder && $0.isMounted }
            if folder.map({ page.session.originalURL.path.hasPrefix($0.listed + "/") }) != true { page.isDisturbed = true }
        }
        if publishes { rescan() }
    }

    /// 会话跟上列表：移除了的按删除处理，并掉的跟到留下的那一行。
    func follow() {
        let removed = followed.filter { rows[$0.key] == nil && merged[$0.value] == nil }.values.sorted()
        followed = rows
        for row in removed {
            let change = FileChange(path: row, kind: .deleted, isDirectory: true, operationID: UUID())
            channel.publish(FileChangeBatch(changes: [change]))
        }
        pool.externalFoldersDidChange(merged: merged)
        if !merged.isEmpty { channel.publish(FileChangeBatch(internalRewrites: merged, mergesIntoExisting: true)) }
        merged = [:]
    }

    /// 再挂上的是新的一行，认不得以前的。
    func mount(_ index: Int, as row: WorkspacePath) {
        folders[index].isMounted = true
        folders[index].listed = folders[index].address
        folders[index].absorbed = []
        rows[folders[index].id] = row
        relist()
        follow()
    }

    /// 替 `index` 那一行重新授权，选中了 `other`。
    func merge(_ index: Int, into other: Int) {
        guard let row = rows[folders[index].id], let target = rows[folders[other].id] else { return }
        merged[row] = target
        folders[index].isMounted = false
        folders[other].absorbed.formUnion(folders[index].absorbed.union([folders[index].id]))
        for page in pages where page.folder == folders[index].id { page.folder = folders[other].id }
        relist()
    }

    func rescan(removing paths: [WorkspacePath] = []) {
        channel.publish(FileChangeBatch(changes: paths.map { FileChange(path: $0, kind: .deleted) }, isRescan: true))
    }

    func open(_ name: String, in id: Int) {
        guard let folder = rows[id], followed[id] == folder, let url = list.url(for: folder.appending(name)) else { return }
        let path = folder.appending(name)
        var created: MemoryDocument?
        let session = pool.obtain(path: path, fileURL: url, reuse: { _ in }) {
            let document = MemoryDocument(fileURL: url, files: files)
            created = document
            return Session(logicalPath: path, document: document, files: files, clock: clock)
        }
        guard let session else { return }
        guard let created else {
            pages.first { $0.session === session }?.isOpen = true
            return
        }
        let page = Page(session, folder: id, owner: owners[url.path] ?? "?")
        session.mark = id * 100 + (Int(page.owner) ?? 50)
        pages.append(page)
        writers[created.instanceID] = page
    }

    /// 不经协调的外部改名，里面的文件当场都换了地址。`isNoticed`：开着的文稿知不知道，不知道的还认着老地方。
    func moveFolder(_ index: Int, to target: String, isNoticed: Bool) {
        let old = folders[index].address
        for page in pages where page.session.originalURL.path.hasPrefix(old + "/") { page.isDisturbed = true }
        for source in files.allURLs(under: URL(fileURLWithPath: old)).sorted(by: { $0.path < $1.path }) {
            guard let text = files.text(at: source) else { continue }
            let path = target + source.path.dropFirst(old.count)
            files.removeSilently(at: source)
            install(text, at: path, owner: owners.removeValue(forKey: source.path) ?? "?")
            if isNoticed { for observer in files.moveObservers { observer(source, URL(fileURLWithPath: path)) } }
        }
        folders[index].address = target
    }
}

// MARK: - 随机的步骤

@available(macOS 15, iOS 18, *)
@MainActor
private final class Simulation {
    private enum Action {
        case renameOutside, relocate, merge, remove, stopRemoving, mountAgain, newcomer, unplug, plugIn, editOutside, replaceOutside
        case open, type, attach, save, saveCopy, close, resolveConflict, hold, release, wait
    }

    let log: SequenceRun
    private var random: SeededGenerator
    private let world: World
    private let actions: [Action]
    private var tasks: [Task<Void, Never>] = []
    /// 每一次移除。用户点了「取消」、停住了的，不能又移除掉。
    private final class Removal {
        let folder: Int, operation = FileOperation()
        var isStopped = false, isDone = false
        init(_ folder: Int) { self.folder = folder }
    }
    private var removals: [Removal] = []
    /// 列表已经换上，会话还没跟上。
    private var isRelisting = false
    private var checkedWrites = 0, checkedCopies = 0
    private var copied: Set<String> = []
    private static let copies = URL(fileURLWithPath: "/副本")

    init(seed: UInt64) {
        random = SeededGenerator(seed: seed)
        log = SequenceRun(seed: seed, verbose: SequenceRun.seeds("FOLDER_INTERLEAVING").count == 1)
        var weights: [(Action, Int)] = [
            (.renameOutside, 3), (.relocate, 5), (.merge, 1), (.remove, 1), (.stopRemoving, 1), (.mountAgain, 2), (.newcomer, 1), (.editOutside, 1), (.replaceOutside, 1),
            (.open, 2), (.type, 4), (.attach, 1), (.save, 2), (.saveCopy, 1), (.close, 2), (.resolveConflict, 1),
            (.hold, 1), (.release, 1), (.wait, 1),
        ]
        // 一半的序列里，文件夹在随时会拔掉的盘上
        if Bool.random(using: &random) { weights += [(.unplug, 2), (.plugIn, 1)] }
        world = World(using: &random)
        actions = weights.flatMap { Array(repeating: $0, count: $1) }
    }

    /// 走完一组，返回违反了什么。
    func run() async -> String? {
        for id in 0..<3 where id == 0 || Bool.random(using: &random) { world.open("稿.md", in: id) }
        await breathe(30)
        for number in 0..<40 {
            await perform(actions.randomElement(using: &random)!, number)
            await breathe()
            if let message = violation() {
                world.files.releaseCoordination()
                return message
            }
        }
        await world.backups.drain()
        if !isRelisting, let message = await relaunched() { return "途中进程没了，" + message }
        await settle()
        if let message = violation() { return message }
        if let message = await unsettled() { return message }
        return await relaunched().map { "收尾以后重开，" + $0 }
    }

    private func breathe(_ count: Int = 12) async { for _ in 0..<count { await Task.yield() } }

    private func page(where matches: (World.Page) -> Bool = { _ in true }) -> World.Page? {
        world.pages.filter { !$0.session.isClosed && $0.isOpen && matches($0) }.randomElement(using: &random)
    }

    private func perform(_ action: Action, _ number: Int) async {
        let index = Int.random(in: world.folders.indices, using: &random)
        let folder = world.folders[index]
        switch action {
        case .renameOutside:
            // 有改名的，也有挪了地方、名字还一样的
            let target = "/外/\(folder.id)/" + ["资料", "文集", "资料\(number)", "挪\(number)/资料"].randomElement(using: &random)!
            guard target != folder.address, world.list.unplugged.isDisjoint(with: [folder.address, target]),
                  world.files.allURLs(under: URL(fileURLWithPath: target)).isEmpty else { return }
            // 移动通知有当场到的、晚到的、到两次的，也有不来的；还有系统根本不知道挪了的
            let delays = (0..<4).map { _ in [[0], [0], [60], [900], []].randomElement(using: &random)! }, isNoticed = Int.random(in: 0..<3, using: &random) > 0
            log.record("外面把\(folder.id)改名为\(target)，通知\(isNoticed ? "\(delays)" : "一直没有")")
            world.files.deliveryDelays = delays
            world.moveFolder(index, to: target, isNoticed: isNoticed)
            world.files.deliveryDelays = []
        case .relocate, .merge:
            guard folder.isMounted, !isRelisting else { return }
            let gap = [0, 0, 3, 12].randomElement(using: &random)!
            if action == .merge {
                let others = world.folders.indices.filter { $0 != index && world.folders[$0].isMounted }
                guard let other = others.randomElement(using: &random) else { return }
                log.record("\(folder.id)并进\(world.folders[other].id)，隔\(gap)会话才跟上")
                world.merge(index, into: other)
            } else {
                log.record("重选\(folder.id)，或者按书签接回来（\(folder.address)），隔\(gap)会话才跟上")
                world.folders[index].listed = folder.address
                world.relist()
            }
            isRelisting = true
            await breathe(gap)
            if gap > 4 { await world.clock.advance(by: gap * 10, waiting: false) }
            world.follow()
            isRelisting = false
        case .remove: remove(index)
        case .stopRemoving:
            guard let removal = removals.filter({ $0.operation.canCancel }).randomElement(using: &random) else { return }
            removal.isStopped = removal.operation.cancel()
            log.record("取消移除\(removal.folder)：\(removal.isStopped ? "停住了" : "来不及了")")
        case .mountAgain:
            guard !folder.isMounted, !isRelisting else { return }
            log.record("再挂上\(folder.id)")
            world.mount(index, as: WorkspacePath(externalFolder: UUID(using: &random)))
        case .newcomer:
            let path = folder.listed + "/稿.md"
            guard folder.address != folder.listed, !world.files.fileExists(at: URL(fileURLWithPath: path)) else { return }
            log.record("\(folder.id)的原址上来了别人的文件夹")
            let owner = "\(10 + folder.id)"
            world.install("\(owner):别人的\(number)\n", at: path, owner: owner)
            // 原件不见了、还没核对完的页：同一地址又有了文件，按「原件重现」重读，之后就是它的
            for page in world.pages where !page.session.isDetached && !page.session.backing.isWriteLockedPermanently
                && page.session.originalURL.path == path { page.owner = owner }
        case .unplug:
            guard folder.isMounted, folder.address == folder.listed, let row = world.followed[folder.id], !isRelisting,
                  world.list.unplugged.insert(folder.listed).inserted else { return }
            log.record("拔掉\(folder.id)的盘")
            world.rescan(removing: ["稿.md", "注.md"].map(row.appending))
        case .plugIn:
            guard let root = world.list.unplugged.sorted().randomElement(using: &random) else { return }
            log.record("插回\(root)")
            world.list.unplugged.remove(root)
            world.rescan()
        case .editOutside:
            guard let page = page(), let owner = ownerOnDisk(of: page) else { return }
            log.record("外面改了\(page.session.fileURL.path)")
            world.files.writeExternally("\(owner):外\(number)\n", at: page.session.fileURL)
        case .replaceOutside:
            guard let page = page(), let owner = ownerOnDisk(of: page) else { return }
            let url = page.session.fileURL, comesBack = Bool.random(using: &random)
            log.record("外面\(comesBack ? "原子替换" : "删了")\(url.path)")
            for page in world.pages where page.session.originalURL == url { page.isDisturbed = true }
            try? world.files.deleteExternally(at: url)
            if comesBack { world.install("\(owner):换\(number)\n", at: url.path, owner: owner) }
        case .open:
            let name = ["稿.md", "稿.md", "注.md"].randomElement(using: &random)!
            log.record("从列表打开\(folder.id)的\(name)")
            world.open(name, in: folder.id)
        case .type:
            guard let page = page(where: { $0.session.canEdit }) else { return }
            type("\(page.owner):字\(number)\n", in: page)
        case .attach:
            guard let page = page(where: { $0.session.canEdit && $0.session.attachment == nil }) else { return }
            log.record("往\(describe(page))里贴图")
            let session = page.session
            session.attachment = Task {
                defer { session.attachment = nil }
                _ = try? await world.files.read(at: URL(fileURLWithPath: "/图"))
                guard session.canEdit, !session.isCheckingExternalRemoval else { return }
                type(session.currentText + "图\(number)\n", in: page)
            }
        case .save:
            guard let page = page() else { return }
            log.record("保存\(describe(page))")
            tasks.append(Task { _ = await page.session.flushSaveIfNeeded() })
        case .saveCopy:
            guard let page = page() else { return }
            log.record("另存\(describe(page))")
            tasks.append(Task { _ = await page.session.saveCopyOfCurrentText(into: Self.copies) })
        case .close: close()
        case .resolveConflict:
            guard let page = page(where: { $0.session.hasExternalConflict }) else { return }
            let keepsMine = Bool.random(using: &random)
            log.record("\(describe(page))的冲突，\(keepsMine ? "保留我的" : "重新载入")")
            tasks.append(Task { if keepsMine { await keepMine(page.session) } else { await reload(page.session) } })
        case .hold:
            log.record("协调都停住")
            world.files.holdCoordination()
        case .release:
            log.record("协调放开")
            world.files.releaseCoordination()
        case .wait:
            let time = [0, 40, 110, 300, 1200, 2500].randomElement(using: &random)!
            log.record("过\(time)毫秒")
            await world.clock.advance(by: time, waiting: false)
            if Bool.random(using: &random) { world.rescan() }
        }
    }

    private func describe(_ page: World.Page) -> String { "\(page.session.logicalPath)[\(page.owner)]" }

    private func ownerOnDisk(of page: World.Page) -> String? {
        world.files.fileExists(at: page.session.fileURL) ? world.owners[page.session.fileURL.path] : nil
    }

    private func type(_ text: String, in page: World.Page) {
        log.record("在\(describe(page))里打“\(text.dropLast())”")
        page.session.applyExternalBatchReplacement(text)
        if page.session.currentText == text { page.typed = text }
    }

    private func remove(_ index: Int) {
        let folder = world.folders[index]
        guard folder.isMounted, world.folders.filter(\.isMounted).count > 1, let row = world.followed[folder.id] else { return }
        log.record("移除\(folder.id)")
        let removal = Removal(folder.id)
        removals.append(removal)
        tasks.append(removal.operation.start { [self] in
            do {
                try await world.pool.withClosedDocuments(at: [row]) {
                    // 等着关稿的时候它可能并进了别处、移除了又挂上
                    guard world.rows[folder.id] == row, world.folders[index].isMounted else { throw CancellationError() }
                    guard removal.operation.enter() else { throw CancellationError() }
                    defer { removal.operation.leave(changed: true) }
                    world.folders[index].isMounted = false
                    removal.isDone = true
                    for page in world.pages where page.folder == folder.id { page.folder = nil }
                    world.relist()
                    isRelisting = true
                    await breathe(3)
                }
                world.follow()
                isRelisting = false
                log.record("  移除\(folder.id)做完")
            } catch { log.record("  移除\(folder.id)没做成：\(error.localizedDescription)") }
        })
    }

    private func close() {
        guard let page = page(where: { !$0.isClosing }) else { return }
        let session = page.session, answer = ["放弃", "另存", "取消"].randomElement(using: &random)!
        log.record("关\(describe(page))，存不进就\(answer)")
        page.isClosing = true
        tasks.append(Task {
            defer { page.isClosing = false }
            if await world.pool.flushBeforeRelease([session]) != nil {
                switch answer {
                case "放弃":
                    guard world.pool.discardNow(
                        id: session.id, revision: session.mutationRevision, text: session.currentText, willClose: {}
                    ) else { return }
                    page.typed = nil
                case "另存":
                    let isSettled = await world.pool.settleRemedy(
                        session, revision: session.mutationRevision, text: session.currentText, reason: session.unsavedCloseReason,
                        keepCopy: true, stillRequested: { true },
                        saveCopy: { await session.saveCopyOfCurrentText(into: Self.copies) != nil },
                        referencedOutside: { false }, willDiscard: {}
                    )
                    guard isSettled, session.isClosed || !session.needsAttentionBeforeLeaving else { return }
                default: return
                }
            }
            page.isOpen = false
            world.pool.pruneUnused(
                keeping: Set(world.pages.filter(\.isOpen).map(\.session.id)), activeWindowIDs: []
            ) { [world] id in !world.pages.contains { $0.isOpen && $0.session.id == id } }
        })
    }

    /// 和 App 的「重新载入磁盘版本」同样的先后。
    private func reload(_ session: World.Session) async {
        await session.resolveConflictInQueue {
            guard let disk = await session.coordinatedReadDataWithModDate(), session.isStillResolvable else { return }
            let decoded = DecodedDocumentText(decoding: disk.data)
            guard await session.saveConflictBackups(
                for: [], excludingContents: ConflictContent(decoded), extraDiskData: nil, extraLocalData: session.unsavedLocalDataForBackup
            ), session.isStillResolvable else { return }
            await session.finishConflictResolutionAdoptingDisk(fallback: decoded, modDate: disk.modDate)
        }
    }

    /// 和 App 的「保留我的版本」同样的先后。
    private func keepMine(_ session: World.Session) async {
        await session.resolveConflictInQueue {
            let mine = session.latestTextSnapshot()
            guard let disk = await session.coordinatedReadDataWithModDate(), session.isStillResolvable,
                  await session.saveConflictBackups(for: [], excludingContents: ConflictContent(editorText: mine), extraDiskData: disk.data),
                  session.isStillResolvable else { return }
            session.noteKnownDiskModificationDate(disk.modDate)
            switch await session.saveLocalConflictVersion(overwriting: SessionBackup.digest(disk.data)) {
            case .saved: if session.isStillResolvable { session.refreshRemainingConflictStateAfterResolution() }
            case .diskChanged, .failed: session.refreshConflictState()
            }
        }
    }

    // MARK: - 任何时候都要成立的

    private func violation() -> String? {
        let files = world.files
        for write in files.writeLog[checkedWrites...] {
            guard let page = write.writerID.flatMap({ world.writers[$0] }) else { return "不知道是谁写的：\(write)" }
            if world.owners[write.url.path] != page.owner { return "“\(write.text)”写到了别人的文件\(write.url.path)" }
        }
        checkedWrites = files.writeLog.count
        copied.formUnion(files.copies[checkedCopies...].compactMap(files.text(at:)))
        checkedCopies = files.copies.count
        let kept = copied.union(files.writeLog.map(\.text))
        if let removal = removals.first(where: { $0.isStopped && $0.isDone }) { return "取消了移除\(removal.folder)，还是移除了" }
        for page in world.pages {
            let session = page.session, path = session.logicalPath
            if let typed = page.typed, !kept.contains(typed),
               session.isClosed || world.pool.session(id: session.id) !== session || session.currentText != typed {
                return "“\(typed)”丢了（关闭\(session.isClosed)，断开\(session.isDetached)，现在是“\(session.currentText)”）"
            }
            guard !session.isClosed else { continue }
            if session.isDetached, !page.isDisturbed { return "\(describe(page))的原件好好的，却断开了" }
            if !isRelisting, let row = page.folder.flatMap({ world.followed[$0] }), path.root != row {
                return "\(describe(page))不在自己那一行\(row)里"
            }
            if world.pool.existingSession(for: path) === session,
               session.isDetached || session.isFrozen || session.isPendingExternalMoveDetach { return "断开的\(path)占着路径" }
        }
        guard !isRelisting else { return nil }
        for (path, snapshot) in world.snapshots where snapshot.caretOffset != 0 {
            guard let folder = world.folders.first(where: { world.followed[$0.id] == path.root }) else { continue }
            let owner = snapshot.caretOffset / 100
            if owner != folder.id, !folder.absorbed.contains(owner) { return "\(path)记着文件夹\(owner)的光标位置" }
        }
        return nil
    }

    // MARK: - 都做完以后

    private func settle() async {
        log.record("收尾")
        world.list.unplugged = []
        for _ in 0..<3 {
            world.files.releaseCoordination()
            await world.clock.advance(by: 5000, waiting: false)
            world.rescan()
            await breathe(40)
            for task in tasks + world.clock.startedActions { await task.value }
            for page in world.pages { await page.session.waitForChecks() }
        }
    }

    private func unsettled() async -> String? {
        await world.backups.drain()
        for page in world.pages where !page.session.isClosed {
            let session = page.session, path = session.logicalPath
            if !world.list.isInaccessible(path), !session.isDetached {
                if session.backing.isWriteLockedPermanently { return "\(describe(page))锁死了，又没有断开" }
                guard world.pool.existingSession(for: path) === session else {
                    if world.list.url(for: path) == nil { continue }
                    return "连着原件的\(describe(page))不在路径上"
                }
                if world.files.fileExists(at: session.originalURL) {
                    if session.isCheckingExternalRemoval { return "\(describe(page))原件在，还停在核对里" }
                    if session.isLoaded, !session.hasExternalConflict {
                        let isSaved = await session.flushSaveIfNeeded()
                        if !isSaved || world.files.text(at: session.originalURL) != session.currentText {
                            return "\(describe(page))没断开、没冲突，还是存不进"
                        }
                    }
                }
            }
            await world.backups.drain()
            guard session.hasUnkeptChanges else { continue }
            guard let draft = world.disk.drafts[session.id], draft.text == session.currentText else { return "\(describe(page))没存的字不在备份里" }
            if draft.detached != session.isDetached, !session.isCheckingExternalRemoval { return "\(path)断开\(session.isDetached)，备份记着\(draft.detached)" }
        }
        if let row = world.rows.values.sorted().first(where: { world.pool.isBusy($0, includingAncestors: true) }) { return "\(row)一直忙" }
        let alive = Set(world.pages.filter { !$0.session.isClosed }.map(\.session.id))
        if let left = world.disk.drafts.first(where: { !alive.contains($0.key) })?.value { return "会话已经关了，备份还在：\(left.logicalPath)“\(left.text)”" }
        return nil
    }

    /// 此刻进程没了，重开：每份备份都记着现在的那一行，都原样回来，不占别人的路径，不往别处写。
    private func relaunched() async -> String? {
        for page in world.pages where !page.session.isClosed && page.folder != nil && page.session.hasUnkeptChanges {
            let path = page.session.logicalPath
            if let draft = world.disk.drafts[page.session.id], draft.logicalPath != path { return "备份记着\(draft.logicalPath)，会话在\(path)" }
        }
        let next = World(relaunching: world)
        var restored: [(draft: SessionBackup, session: World.Session, document: MemoryDocument)] = []
        for draft in world.disk.drafts.values.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            let url = next.list.url(for: draft.logicalPath)
            let document = MemoryDocument(fileURL: url ?? draft.origin.url, files: next.files)
            guard let session = next.pool.restore(draft, at: url, create: {
                World.Session(id: draft.id, logicalPath: draft.logicalPath, document: document, files: next.files, clock: next.clock)
            }) else { return "备份\(draft.logicalPath)没恢复出来" }
            restored.append((draft, session, document))
        }
        await breathe(40)
        for (_, session, _) in restored { await session.waitForOpening() }
        func isLost(_ draft: SessionBackup, _ session: World.Session) -> Bool {
            session.currentText != draft.text && next.files.text(at: session.fileURL) != draft.text
        }
        for (draft, session, _) in restored where isLost(draft, session) { return "“\(draft.text)”没了，现在是“\(session.currentText)”" }
        await next.clock.advance(by: 3000)
        await breathe(40)
        for (draft, session, document) in restored {
            if isLost(draft, session) { return "过了一会儿“\(draft.text)”没了，现在是“\(session.currentText)”" }
            let owner = world.pages.first { $0.session.id == draft.id }?.owner
            if let wrong = next.files.writeLog.first(where: { $0.writerID == document.instanceID && next.owners[$0.url.path] != owner }) {
                return "“\(wrong.text)”写到了别人的文件\(wrong.url.path)"
            }
            if session.isDetached {
                if next.pool.existingSession(for: session.logicalPath) === session { return "旧页占着路径" }
            } else if !session.hasExternalConflict, next.files.text(at: session.fileURL) != session.currentText {
                return "接着写的“\(session.currentText)”没存进去"
            }
        }
        return nil
    }
}
