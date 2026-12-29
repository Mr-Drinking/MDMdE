// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest
@testable import MDMdE

/// 重开 App，各份数据按任意先后到，中间还会再断开（重构 R9）。上次开着的、最近的、收藏的、没存的字，本机、iCloud 和两个外部文件夹里都有，
/// 其中几篇在两次启动之间被删了。每一步以后核对：
///   1. 一份从启动起就没有结果，它的标签页、最近项目、最近关闭、收藏、备份一条不少；还在的文稿，什么时候都不少；
///   2. 别处不管怎样，本机的文稿打得开、能改、能存；
///   3. 都好了以后不用重启：没存的字接回来能存进原件，没有了的那几条去掉。
/// 「有没有结果」按这里摆的故障算，不问 App。出错时按种子重放：`TEST_RUNNER_MDMDE_LAUNCH_SEED`、`TEST_RUNNER_MDMDE_LAUNCH_SEQUENCES`。
@MainActor
final class LaunchStageSequenceTests: XCTestCase {
    func testRandomLaunches() async throws {
        let variables = ProcessInfo.processInfo.environment
        let first = variables["MDMDE_LAUNCH_SEED"].flatMap(UInt64.init) ?? 1
        let count = variables["MDMDE_LAUNCH_SEQUENCES"].flatMap(UInt64.init) ?? 40
        for seed in first..<(first + count) {
            let run = try LaunchRun(seed: seed)
            let problem = try await run.play(steps: 12)
            run.cleanUp()
            if let problem { return XCTFail("种子 \(seed)：\(problem)\n\(run.log.joined(separator: "\n"))") }
        }
    }
}

@MainActor
private final class LaunchRun {
    private enum Part: CaseIterable { case local, cloud, papers, drive }
    private struct Item { var path: WorkspacePath; let part: Part; let url: URL; var isGone = false; var draft: String? }

    private(set) var log: [String] = []
    private var random: SplitMix
    private let env: LaunchEnvironment
    private let gate: CloudGate
    private var folders: [Part: URL] = [:]
    private var items: [Item] = []
    private var app: LaunchedApp!

    /// 摆着的故障。
    private var faults: [Part: String] = [:]
    /// 启动以来一次都没好过的。
    private var unresolved: Set<Part> = []
    /// 启动时盘没插着：等重新授权的时候，没存的字按 R3 的规则恢复成只读页，盘插上以后也不接回去，可以另存副本。
    private var unpluggedAtLaunch: Set<Part> = []
    /// 冻结的时候还记着的、其实已经没有了的云端文稿：同一账号接回来不清，要一直留到下次启动。
    private var keptByFreeze: Set<WorkspacePath> = []

    private var tabs: [UUID: WorkspacePath] = [:]
    private var closed: Set<WorkspacePath> = []
    private var edits = 0

    init(seed: UInt64) throws {
        random = SplitMix(state: seed)
        env = try LaunchEnvironment()
        gate = CloudGate(env.container)
        folders = [
            .local: env.documents.appending(path: "斟酌笔记"), .cloud: env.cloudDocuments,
            .papers: try env.makeFolder("外面/资料", [:]), .drive: try env.makeFolder("外面/盘", [:]),
        ]
        for (part, prefix) in [(Part.local, "斟酌笔记/"), (.cloud, "iCloud://"), (.papers, "External://资料/"), (.drive, "External://盘/")] {
            // 连同「本机.md」一共十二篇：最近项目只留十二条，再多就是挤掉的
            for name in part == .local ? ["甲.md", "乙.md"] : ["甲.md", "乙.md", "丙.md"] {
                let url = folders[part]!.appending(path: name)
                try Data("# \(name)\n".utf8).write(to: url)
                items.append(Item(path: "\(prefix)\(name)", part: part, url: url))
            }
        }
    }

    func cleanUp() {
        gate.open()
        for part in Part.allCases { if faults[part] != nil { try? fix(part) } }
        app = nil
        env.cleanUp()
    }

    private func chance(_ percent: UInt64) -> Bool { random.next() % 100 < percent }
    private func pick<T>(_ list: [T]) -> T? { list.isEmpty ? nil : list[Int(random.next() % UInt64(list.count))] }

    // MARK: 走

    func play(steps: Int) async throws -> String? {
        if let problem = try await firstRun() { return problem }
        for part in [Part.cloud, .papers, .drive] where chance(70) { try breakDown(part, atLaunch: true) }
        unresolved = Set(faults.keys)
        unpluggedAtLaunch = Set(faults.filter { $0.value == "拔了" }.keys)
        let isLate = chance(40)
        log.append("重开App\(isLate ? "，窗口晚一点才显示" : "")")
        app = LaunchedApp(env, cloud: gate, waitsForPresentation: isLate, usesRandomIDs: true)
        app.shared.iCloudResultLimit = .milliseconds(200)
        if let problem = check() { return "刚启动：\(problem)" }
        for _ in 0..<steps {
            do {
                guard let step = try await step() else { continue }
                log.append(step)
            } catch let broken as Broken { return broken.text }
            for _ in 0..<(random.next() % 8) { await Task.yield() }
            if chance(40) { try await Task.sleep(for: .milliseconds(Int(random.next() % 15))) }
            if let problem = check() { return problem }
        }
        return try await settle()
    }

    /// 上一次运行：随便开几篇、关一篇，收藏几篇，有的留着没存的字；退出以后有几篇在外面被删了。
    private func firstRun() async throws -> String? {
        env.defaults.set(true, forKey: ICloudSyncService.userEnabledDefaultsKey)
        var app: LaunchedApp! = LaunchedApp(env, cloud: gate, usesRandomIDs: true)
        guard await wait({ app.store.isFile("iCloud://甲.md") }) else { return "第一次运行接不上iCloud" }
        for part in [Part.papers, .drive] {
            app.window.revealTarget = nil
            app.window.mountFolder(url: folders[part]!, replacingWorkspaceID: nil)
            guard await wait({ app.window.revealTarget != nil }) else { return "第一次运行挂不上文件夹" }
            // 编号是随机的，挂上了才知道
            for index in items.indices where items[index].part == part {
                guard let path = app.store.externalNames.path(of: items[index].path.shown) else { return "名字表里没有 \(items[index].path.address)" }
                items[index].path = path
            }
        }
        for index in items.indices.shuffled(using: &random) where chance(80) {
            let path = items[index].path
            app.window.openFile(path, inNewTab: true)
            if chance(40) { app.window.toggleFavorite(path) }
            if chance(35), let session = app.window.documentSession(for: path) {
                guard await wait({ session.isLoaded && session.canEdit }) else { return "第一次运行打不开\(path.address)" }
                items[index].draft = "\(path.address)没存的字"
                session.applyExternalBatchReplacement(items[index].draft!)
                _ = await session.backUpNow()?.value
            } else if chance(30), let tab = app.window.tabs.first(where: { $0.documentPath == path })?.id {
                app.window.closeTab(tab)
                guard await wait({ app.window.recentlyClosed.contains { $0.documentPath == path } }) else { return "第一次运行关不掉\(path.address)" }
            }
        }
        app.window.saveTabs()
        tabs = Dictionary(uniqueKeysWithValues: app.window.tabs.compactMap { tab in tab.documentPath.map { (tab.id, $0) } })
        closed = Set(app.window.recentlyClosed.compactMap(\.documentPath))
        recent = Set(app.shared.recent).intersection(items.map(\.path))
        favorites = Set(app.shared.favorites)
        log.append("上次开着\(tabs.values.sorted())，关了\(closed.sorted())，没存的\(items.filter { $0.draft != nil }.map(\.path))")
        // 进程没了：不存原件，也不再有人占着
        for session in items.compactMap({ app.shared.sessions.existingSession(for: $0.path) }) { await session.discardAndCloseDocument() }
        app = nil
        guard await wait({ self.env.ledger.activeFolders.isEmpty }) else { return "第一次运行没放掉访问" }
        for index in items.indices where items[index].part != .local && items[index].draft == nil && chance(35) {
            try FileManager.default.removeItem(at: items[index].url)
            items[index].isGone = true
        }
        log.append("外面删了\(items.filter(\.isGone).map(\.path))")
        return nil
    }

    private var recent: Set<WorkspacePath> = []
    private var favorites: Set<WorkspacePath> = []

    private func breakDown(_ part: Part, atLaunch: Bool = false) throws {
        let folder = folders[part]!
        switch part {
        case .local: return
        case .cloud:
            if atLaunch, chance(50) {
                gate.close()
                faults[part] = "容器取不到"
            } else {
                try setListable(folder, false)
                faults[part] = "列不出"
            }
        case .papers, .drive:
            // 正开着的不拔：拔了以后会话怎么办归别的用例管
            if atLaunch, chance(50) {
                env.unplug(folder)
                faults[part] = "拔了"
            } else {
                try setListable(folder, false)
                faults[part] = "列不出"
            }
        }
        log.append("  \(part) \(faults[part]!)")
    }

    private func fix(_ part: Part) throws {
        let folder = folders[part]!
        switch faults[part] {
        case "容器取不到": gate.open()
        case "拔了": env.plug(folder)
        case "列不出": try setListable(folder, true)
        default: return
        }
        faults[part] = nil
        unresolved.remove(part)
    }

    private func setListable(_ folder: URL, _ listable: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: listable ? 0o755 : 0o300], ofItemAtPath: folder.path)
    }

    private func step() async throws -> String? {
        switch random.next() % 100 {
        case 0..<22:
            guard let part = pick(Array(faults.keys).sorted { "\($0)" < "\($1)" }) else { return nil }
            let was = faults[part]!
            try fix(part)
            if chance(70) { rescan() }
            return "\(part) 好了（\(was)）"
        case 22..<30:
            guard let part = pick([Part.cloud, .papers, .drive].filter { faults[$0] == nil }) else { return nil }
            try breakDown(part)
            if chance(70) { rescan() }
            return "\(part) 又列不出了"
        case 30..<45:
            rescan()
            return "回前台重扫"
        case 45..<55:
            guard !app.window.acceptsBackups else { return nil }
            app.window.presentRecoveredDrafts()
            return "窗口显示了"
        case 55..<62:
            // 账号标识读不出，过一会儿又读到：冻结，再由用户重新载入
            guard faults[.cloud] == nil else { return nil }
            gate.switchAccount(to: nil, container: env.container)
            NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
            keptByFreeze.formUnion(items.filter { $0.isGone && $0.part == .cloud && isRecorded($0.path) }.map(\.path))
            if chance(50) { try await Task.sleep(for: .milliseconds(3)) }
            gate.switchAccount(to: "account-A", container: env.container)
            NotificationCenter.default.post(name: .NSUbiquityIdentityDidChange, object: nil)
            return "iCloud冻结又恢复"
        case 62..<70:
            guard app.shared.isICloudRecoveredAwaitingReload else { return nil }
            Task { [shared = app.shared] in await shared.reloadFrozenICloudSessions() }
            return "重新载入"
        case 70..<85:
            guard let path = pick(items.filter { recent.contains($0.path) }.map(\.path)) else { return nil }
            app.window.toastMessage = nil
            app.window.openFile(path, inNewTab: true)
            // 等重新授权的弹出选择器
            guard app.window.currentDocument == path || app.window.toastMessage != nil || app.shared.sessions.isBusy(path)
                || app.store.workspaceNeedsReauth(forPath: path) else {
                throw Broken(text: "点了最近项目 \(path.address) 没有反应")
            }
            return "点最近项目 \(path.address)：\(app.window.toastMessage ?? "开了")"
        case 85..<92:
            guard let tab = pick(app.window.recentlyClosed), let path = tab.documentPath else { return nil }
            let known = items.first { $0.path == path }
            app.window.reopenClosedTab(tab.id)
            guard !app.window.recentlyClosed.contains(where: { $0.id == tab.id }) else {
                if app.store.stage(ofPath: path) == .complete, !app.store.workspaceNeedsReauth(forPath: path) { throw Broken(text: "\(path.address) 那一份齐了，却重新打不开") }
                return "重新打开 \(path.address)，先等着"
            }
            closed.remove(path)
            keptByFreeze.remove(path)
            guard app.window.currentDocument == path || known?.isGone == true else { throw Broken(text: "重新打开 \(path.address) 却没开成") }
            return "重新打开 \(path.address)"
        default:
            // 不变量 2：别处不管怎样，本机的照常
            edits += 1
            let path: WorkspacePath = "斟酌笔记/本机.md", text = "改\(edits)"
            app.window.openFile(path, inNewTab: true)
            guard app.window.currentDocument == path, await wait({ self.app.window.documentSession(for: path)?.canEdit == true }),
                  let session = app.window.documentSession(for: path), await wait({ session.isLoaded })
            else { throw Broken(text: "本机的文稿打不开") }
            session.applyExternalBatchReplacement(text)
            guard await session.flushSaveIfNeeded(),
                  try String(contentsOf: env.documents.appending(path: path.inner), encoding: .utf8) == text + "\n"
            else { throw Broken(text: "本机的文稿存不进") }
            return "改了本机的文稿"
        }
    }

    private struct Broken: Error { let text: String }

    private func rescan() { Task { [shared = app.shared] in await shared.rescanAndCheckExternalModifications() } }

    // MARK: 核对

    private func isRecorded(_ path: WorkspacePath) -> Bool {
        app.shared.recent.contains(path) || app.window.recentlyClosed.contains { $0.documentPath == path } || app.window.tabs.contains { $0.documentPath == path }
    }

    private func check() -> String? {
        for path in keptByFreeze where !isRecorded(path) { return "同一账号接回来，却清掉了 \(path.address)" }
        if Set(app.shared.favorites) != favorites { return "收藏变了：\(favorites.symmetricDifference(app.shared.favorites))" }
        for item in items {
            // 真没有了的，它那一份有过结果才可以去掉
            let mayBeDropped = item.isGone && !unresolved.contains(item.part)
            if recent.contains(item.path), !mayBeDropped, !app.shared.recent.contains(item.path) { return "最近项目少了 \(item.path.address)" }
            if closed.contains(item.path), !mayBeDropped, !app.window.recentlyClosed.contains(where: { $0.documentPath == item.path }) {
                return "最近关闭少了 \(item.path.address)"
            }
            for (id, path) in tabs where path == item.path && !mayBeDropped {
                if app.window.tabs.first(where: { $0.id == id })?.documentPath != path { return "标签页少了 \(path.address)" }
            }
            if let draft = item.draft, !isKept(draft, of: item) { return "没存的字丢了：\(item.path.address)" }
        }
        return nil
    }

    /// 在备份里、在会话里，或者已经存进原件。
    private func isKept(_ draft: String, of item: Item) -> Bool {
        let backups = env.root.appending(path: "Backups")
        let files = (try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? []
        if files.contains(where: { (try? String(contentsOf: $0, encoding: .utf8))?.contains(draft.replacing("/", with: "\\/")) == true }) { return true }
        var isOpen = false
        app.shared.sessions.forEachSession { if $0.currentText == draft { isOpen = true } }
        return isOpen || (try? String(contentsOf: item.url, encoding: .utf8)) == draft + "\n"
    }

    /// 不变量 3：故障都解除，不重启。
    private func settle() async throws -> String? {
        for part in Part.allCases where faults[part] != nil { try fix(part) }
        if !app.window.acceptsBackups { app.window.presentRecoveredDrafts() }
        log.append("都好了")
        guard await wait({ self.app.shared.iCloudFreeze.isUsable || self.app.shared.isICloudFrozen }) else { return "iCloud一直接不上" }
        guard await wait({ self.app.shared.iCloudFreeze.isUsable || self.app.shared.iCloudFreeze.canReload }) else { return "iCloud一直不正常" }
        while app.shared.isICloudFrozen || app.shared.sessions.hasFrozenSessions || app.shared.isReloadingFrozenICloud {
            await app.shared.reloadFrozenICloudSessions()
            if !app.shared.isICloudFrozen, !app.shared.sessions.hasFrozenSessions { break }
            await Task.yield()
        }
        await app.shared.rescanAndCheckExternalModifications()
        await app.store.rescanAllWorkspacesAsync()
        for part in app.store.indexParts where app.store.stage(of: part) != .complete { return "\(part) 停在 \(app.store.stage(of: part))" }
        guard await wait({ self.app.shared.waitingBackups.isEmpty && !self.app.shared.scanningBackups }) else {
            return "备份还等着：\(app.shared.waitingBackups.map(\.logicalPath))"
        }
        if let problem = check() { return "都好了以后：\(problem)" }
        for item in items where item.isGone && !keptByFreeze.contains(item.path) {
            if app.shared.recent.contains(item.path) { return "没有了的还在最近项目里：\(item.path.address)" }
            if app.window.recentlyClosed.contains(where: { $0.documentPath == item.path }) { return "没有了的还在最近关闭里：\(item.path.address)" }
            if app.window.tabs.contains(where: { $0.documentPath == item.path }) { return "没有了的还开着：\(item.path.address)" }
        }
        // 还在的，最近关闭里的都开得回来
        for tab in app.window.recentlyClosed {
            guard let path = tab.documentPath, app.store.isFile(path) else { continue }
            app.window.reopenClosedTab(tab.id)
            guard app.window.currentDocument == path else { return "都好了，\(path.address) 却重新打不开：\(app.window.toastMessage ?? "没有提示")" }
        }
        for item in items where !item.isGone {
            let pages = app.window.tabs.filter { $0.documentPath == item.path }
            // 只读的旧页旁边可以另开一页看现在的原件，两页并存：没存的字看旧页
            guard let tab = pages.first(where: { item.draft != nil && app.window.existingSession(for: $0)?.currentText == item.draft }) ?? pages.first
            else { continue }
            guard await wait({ self.app.window.documentSession(for: item.path, tabID: tab.id)?.isLoaded == true }),
                  let session = app.window.existingSession(for: tab) else { return "打不开 \(item.path.address)" }
            guard let draft = item.draft else { continue }
            guard session.currentText == draft else { return "\(item.path.address) 不是没存的那份：\(session.currentText)" }
            if unpluggedAtLaunch.contains(item.part), session.isDetached { continue }
            guard !session.isDetached, !session.hasExternalConflict, await wait({ session.canEdit }) else {
                return "\(item.path.address) 接不着写：断开\(session.isDetached) 冲突\(session.hasExternalConflict) 冻结\(session.isFrozen)"
            }
            guard await session.flushSaveIfNeeded(), try String(contentsOf: item.url, encoding: .utf8) == draft + "\n" else {
                return "\(item.path.address) 存不进"
            }
        }
        if !env.ledger.violations.isEmpty { return "访问没配对：\(env.ledger.violations)" }
        return nil
    }

    private func wait(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return true
    }
}
