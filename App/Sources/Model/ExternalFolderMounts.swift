// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 外部文件夹的挂载表（从 WorkspaceStore.swift 收出来，修复重构计划 3E-4）。
// 用户用「打开文件夹…」选的、App 自己目录以外的文件夹记在这里。一个文件夹有两样东西，在这个类型里一起变：
//   · 存进偏好的那一行（`MarkdownCore.ExternalFolderTable`）：编号是里面路径的头一级，名字给人看、写进链接，下次启动凭书签找回文件夹；
//   · 打开着的那个地址，和对它一直占着的访问：开始访问着，里面的文件才读写得了。
// 认文件夹、做书签、解析书签、看读不读得了，都可能等提供器回应，全部在后台做（`inspect`、`open`，只看传进来的东西）；
// 表只在主线程上改（`mount`、`adopt`、`unmount`），改的时候不碰磁盘。
// 每一行各自打开、各自扫描，和扫描是同一次（`WorkspaceStore`「扫描与文件索引」）：
//   · 开着的行，原址上还是那个文件夹，一样也不动。里面可能正开着文稿，访问不能停下又重新开始（重构 G3）；
//   · 原址上没有东西了的、等重新授权的：每次扫描都按书签再找一次，找得到就接回来，名字不变。找不到的原样留着：
//     盘可能只是断开一会儿，原样接回来还能接着用，换成等重新授权反而要用户再选一次；
//   · 原址上换成了别的文件夹：这一行从此指着它（系统解析书签先认地址），访问不动，只重做书签。不重做的话，新来的那个
//     哪天删了，书签又会找回原先改了名的那个，和用户另挂的那一行指到同一处。
// 这个类型不知道工作区列表和文件索引。做不出书签的文件夹不挂（修复重构计划 3E-6 第 6 件）：表里每个文件夹都有存下来的书签，
// 重开 App 要么能用，要么留一行等重新授权，不会悄悄没有。
// 名字在挂上、重新选的那一下按 `MarkdownCore.ExternalFolderNaming` 取，去好重和书签一起存进表里；重新打开用存下来的名字，
// 取法改了、别的文件夹移除了，已经挂着的都不改名。编号从挂上到移除一直不变，换了名字、换了地方，指着里面的标签页、收藏都不用动。

import Foundation
import MarkdownCore

/// 一个文件夹是哪一个。先认文件标识，提供器不给标识的才比地址。比较的时候不碰磁盘，在主线程上也能用。
nonisolated struct FolderPlace: Equatable, Sendable {
    let identity: ImportDiskIdentity?
    /// 解开符号链接以后的地址。
    private let path: String

    init(at url: URL) {
        identity = ImportDiskIdentity(at: url)
        path = ICloudWorkspaceRules.normalizeFilePath(url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false))
    }

    func isSame(as other: FolderPlace) -> Bool {
        if let identity, let theirs = other.identity { return identity == theirs }
        return path == other.path
    }
}

/// 打开着的一个文件夹：地址、占着的访问、打开的时候那个地址上是哪一个。放掉它就是结束访问。
nonisolated struct OpenFolder: Sendable {
    let url: URL
    let access: SecurityScopedFileAccess
    let place: FolderPlace
}

final class ExternalFolderMounts {
    /// 一行按什么打开。用户重新选了、书签换了，按原来的打开的那一次就不作数。
    nonisolated struct Basis: Equatable, Sendable {
        fileprivate let bookmark: Data
        fileprivate let pick: UUID?
    }

    /// 用户刚选、还没换上的。给同一个文件夹先后做的书签可能一字不差，靠编号认是哪一次选的。
    private struct Picked {
        let id = UUID()
        let folder: OpenFolder
    }

    /// 打开一行要用的东西，在主线程上取好，交给后台。
    nonisolated struct OpenRequest: Sendable {
        let bookmark: Data
        /// 现在开着的。
        fileprivate let folder: OpenFolder?
        /// 用户刚选的，还没换上。
        fileprivate let picked: OpenFolder?

        /// 用户刚选过：这一行可能换了一个文件夹，里面少了的不算删掉。
        var isPicked: Bool { picked != nil }
    }

    /// 在后台打开一行的结果。`folder` 为空的，等用户重新授权。
    nonisolated struct Opened: Sendable {
        let folder: OpenFolder?
        /// 书签重做了一份，换上的时候记进表里。
        fileprivate let renewedBookmark: Data?
    }

    /// 用户选的一个文件夹，在后台看好了。
    nonisolated struct Pick: Sendable {
        fileprivate let folder: OpenFolder
        /// 它自己叫什么。
        fileprivate let name: String
        /// 做不出来为空。
        fileprivate let bookmark: Data?
        fileprivate let isReadable: Bool
        /// 表里已经指着它的那一行。
        fileprivate let matched: UUID?
        /// 看的时候表里有哪些行。
        fileprivate let seen: Set<UUID>
    }

    private static let tableKey = "mdmde_mountedFolderBookmarks_v1"
    private static let unreadableTablesKey = "mdmde_unreadableMountedFolders_v1"

    private let defaults: UserDefaults
    private let system: SecurityScopeSystem
    /// 本机是 `iPhone` 还是 `iPad`（`WorkspaceStore.localDeviceName`），取名字用。
    private let localDeviceName: String
    /// 给新挂上的一个编号，要从没用过。
    private let newID: (_ folderName: String) -> UUID

    private var table: ExternalFolderTable { didSet { if table != oldValue { needsSaving = true } } }
    private var needsSaving: Bool
    /// 读不出的表另存过几份。有过，就不能凭现在的表里没有说它移除了。
    let unreadableTableCount: Int
    private var folders: [UUID: OpenFolder] = [:]
    /// 用户刚选的，等后台打开。书签刚做出来就解析不回来的，这次运行直接用它。
    private var picked: [UUID: Picked] = [:]
    /// 重新授权时选中了另一个已经挂着的文件夹：等那一行换上了，这一行才取下。
    private var absorbed: [UUID: UUID] = [:]

    /// `newID` 测试里换成由名字算的，用例里好照名字写路径。
    init(
        defaults: UserDefaults, system: SecurityScopeSystem, localDeviceName: String, newID: @escaping (_ folderName: String) -> UUID = { _ in UUID() }
    ) {
        self.defaults = defaults
        self.system = system
        self.localDeviceName = localDeviceName
        self.newID = newID
        let stored = defaults.data(forKey: Self.tableKey), isComplete: Bool
        (table, isComplete) = ExternalFolderTable.decode(stored)
        // 0.6.2 存的名字刚换成现在的写法
        needsSaving = isComplete && stored != nil && table.encode() != stored
        var unreadable = defaults.array(forKey: Self.unreadableTablesKey) as? [Data] ?? []
        if !isComplete, let stored, !unreadable.contains(stored) {
            // 下一次存盘会盖掉它，先原样另存一份（ADR-007「数据安全」）
            unreadable.append(stored)
            defaults.set(unreadable, forKey: Self.unreadableTablesKey)
        }
        unreadableTableCount = unreadable.count
        save()
    }

    /// 变了的存进偏好。
    func save() {
        guard needsSaving, let data = table.encode() else { return }
        defaults.set(data, forKey: Self.tableKey)
        needsSaving = false
    }

    // MARK: - 表里有什么

    /// 按挂上的先后。
    var rows: [ExternalFolderTable.Row] { table.rows }

    func name(of id: UUID) -> String? { table[id]?.name }

    // MARK: - 打开

    /// 没有这一行了为空。
    func basis(of id: UUID) -> Basis? { table[id].map { Basis(bookmark: $0.bookmark, pick: picked[id]?.id) } }

    func openRequest(for id: UUID) -> OpenRequest? {
        table[id].map { OpenRequest(bookmark: $0.bookmark, folder: folders[id], picked: picked[id]?.folder) }
    }

    /// 在后台打开一行，规则见文件开头。
    nonisolated static func open(_ request: OpenRequest, system: SecurityScopeSystem) -> Opened {
        if request.picked == nil, let folder = request.folder {
            guard FileManager.default.fileExists(atPath: folder.url.path) else {
                let found = resolve(request.bookmark, keeping: folder, system: system)
                return Opened(folder: found.folder ?? folder, renewedBookmark: found.renewed)
            }
            let place = FolderPlace(at: folder.url)
            guard let identity = place.identity, identity != folder.place.identity else { return Opened(folder: folder, renewedBookmark: nil) }
            return Opened(
                folder: OpenFolder(url: folder.url, access: folder.access, place: place),
                renewedBookmark: folder.access.isActive ? try? system.makeBookmark(folder.url) : nil
            )
        }
        let found = resolve(request.bookmark, keeping: request.folder, system: system)
        if let folder = found.folder { return Opened(folder: folder, renewedBookmark: found.renewed) }
        guard let picked = request.picked, isReadable(picked.url, hasSecurityScope: picked.access.isActive) else {
            return Opened(folder: nil, renewedBookmark: found.renewed)
        }
        let access = request.folder.flatMap { $0.url.path == picked.url.path ? $0.access : nil } ?? picked.access
        return Opened(folder: OpenFolder(url: picked.url, access: access, place: picked.place), renewedBookmark: found.renewed)
    }

    /// 按书签找到文件夹，开始访问；找不到、读不了的没有。已经在访问这个地址的接着用，不停下又重新开始。
    private nonisolated static func resolve(
        _ bookmark: Data, keeping folder: OpenFolder?, system: SecurityScopeSystem
    ) -> (folder: OpenFolder?, renewed: Data?) {
        guard let (url, isStale) = try? system.resolveBookmark(bookmark) else { return (nil, nil) }
        let access = folder.flatMap { $0.url.path == url.path ? $0.access : nil } ?? SecurityScopedFileAccess(url, system: system)
        // 系统说这份书签过期了：趁现在访问得了，重做一份存起来
        let renewed = isStale && access.isActive ? try? system.makeBookmark(url) : nil
        guard isReadable(url, hasSecurityScope: access.isActive) else { return (nil, renewed) }
        return (OpenFolder(url: url, access: access, place: FolderPlace(at: url)), renewed)
    }

    /// 后台打开、扫描完了，换上。新的访问已经开始了才放掉旧的，中间不断。返回并进这一行、现在取下的那几行。
    /// 还没有存盘，调用方把指着取下那几行的记录都改好了再存（`save`）：中间被关掉的，那几行还在，记录一条不少。
    func adopt(_ opened: Opened, for id: UUID) -> [UUID] {
        guard table[id] != nil else { return [] }
        folders[id] = opened.folder
        picked[id] = nil
        let gone = absorbed.filter { $0.value == id }.map(\.key)
        if let renewed = opened.renewedBookmark { table.renew(renewed, for: id) }
        unmount(gone)
        return gone
    }

    /// 在后台看这个文件在哪几行的文件夹里。开着的看它的地址；没打开过的、原址上没有东西了的，看书签指到哪。
    func rows(containing file: URL) async -> [UUID] {
        let rows = table.rows.map { (id: $0.id, bookmark: $0.bookmark, url: folders[$0.id]?.url) }
        return await FileCoordination.offPool { [system] in
            rows.filter { row in
                let opened = row.url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                let root = opened ?? (try? system.resolveBookmark(row.bookmark))?.url
                return root.map { WorkspaceStore.isSameOrDescendant(file, of: $0) } == true
            }
            .map(\.id)
        }
    }

    // MARK: - 挂载、卸载

    /// 开始访问用户选的地址。挂载之前先调：看这个地址、给它做书签都要先开始访问。
    /// 返回的凭据由调用方拿着，活到挂载做完；表里要直接用这个地址的时候（`mount`）自己会留一份。
    func beginAccess(to url: URL) -> SecurityScopedFileAccess {
        SecurityScopedFileAccess(url, system: system)
    }

    /// 在后台看用户选的这个文件夹：叫什么、做不做得出书签、表里已经有哪一行指着它。
    /// `replacing`：重新授权，用户是替表里这一行重新选的，不和它自己比。
    func inspect(_ url: URL, access: SecurityScopedFileAccess, replacing replacingID: UUID?) async -> Pick {
        let rows = table.rows.filter { $0.id != replacingID }.map { row in
            (id: row.id, bookmark: row.bookmark, folder: folders[row.id], picked: picked[row.id]?.folder)
        }
        let seen = Set(table.rows.map(\.id))
        return await FileCoordination.offPool { [system, localDeviceName] in
            let folder = OpenFolder(url: url, access: access, place: FolderPlace(at: url))
            // 先认打开时记下的是哪一个：几个文件夹在外面互换了名字，记着的地址上现在可能是别的。再看各行的地址上现在是什么；
            // 都对不上，看书签指到哪：文件夹改了名、挪了地方，书签跟得过去
            let matched = rows.first { row in [row.picked, row.folder].contains { $0?.place.isSame(as: folder.place) == true } }
                ?? rows.first { row in row.folder.map { FolderPlace(at: $0.url).isSame(as: folder.place) } == true }
                ?? rows.first { row in
                    (try? system.resolveBookmark(row.bookmark)).map { FolderPlace(at: $0.url).isSame(as: folder.place) } == true
                }
            let bookmark = try? system.makeBookmark(url)
            return Pick(
                folder: folder,
                name: ExternalFolderNaming.displayName(
                    localizedName: (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName,
                    lastPathComponent: url.lastPathComponent,
                    localDeviceName: localDeviceName
                ),
                bookmark: bookmark,
                isReadable: bookmark != nil || Self.isReadable(url, hasSecurityScope: access.isActive),
                matched: matched?.id,
                seen: seen
            )
        }
    }

    /// 把用户选的文件夹记进表里，返回它的工作区 ID。调用方随后扫描这一行，扫完才换上。
    /// 做不出书签就不挂（修复重构计划 3E-6 第 6 件）：表不变（新挂的不进表，已经挂着的照旧，等重新授权的那一行
    /// 仍然等着），抛错。文件夹读不了的报读不了，读得了的报斟酌记不住这个位置（`ExternalFolderNotRememberableError`）。
    func mount(_ pick: Pick, replacing replacingID: UUID?) throws -> UUID {
        // 看的时候认出来的那一行，这期间移除了：移除算数，不又挂一份
        if let matched = pick.matched, table[matched] == nil { throw CocoaError(.fileNoSuchFile) }
        // 看的时候还没有、这期间别处刚挂上的
        let mountedID = pick.matched ?? table.rows.first { row in
            !pick.seen.contains(row.id) && row.id != replacingID
                && (picked[row.id]?.folder ?? folders[row.id])?.place.isSame(as: pick.folder.place) == true
        }?.id
        let replaced = replacingID.flatMap { table[$0]?.id }
        guard let bookmark = pick.bookmark else {
            guard pick.isReadable else { throw CocoaError(.fileReadNoPermission) }
            throw ExternalFolderNotRememberableError(
                folderName: pick.name, keptExistingLocation: mountedID != nil || replaced != nil
            )
        }

        // 这个目录已经挂着（重复挂，或者重新授权时选中了另一个已经挂着的目录）：续上它的书签，不挂第二份；
        // 等重新授权的那一个并进去。重新授权的书签换成新的，还是原来那个工作区。都不是就是新挂的。
        // 文件夹在外面改了名、取名的办法改了，名字都在这时跟上；编号不变，指着里面的都不用动
        if let mountedID, let replaced { absorbed[replaced] = mountedID }
        let id = mountedID ?? replaced ?? newID(pick.name)
        table.pick(id, folderName: pick.name, bookmark: bookmark)
        picked[id] = Picked(folder: pick.folder)
        save()
        return id
    }

    /// 从表里取下：忘掉书签，结束访问，原件不动。还没有存盘，同 `adopt`。
    func unmount(_ ids: [UUID]) {
        for id in ids {
            table.remove(id)
            folders[id] = nil
            picked[id] = nil
            // 要并进去的那一行没有了，等重新授权的照旧等着
            absorbed = absorbed.filter { $0.key != id && $0.value != id }
        }
    }

    /// 直接读不出时，协调着再读一次，提供器不回应就一直等，只在后台用。
    private nonisolated static func isReadable(_ url: URL, hasSecurityScope: Bool) -> Bool {
        let fm = FileManager.default
        if fm.isReadableFile(atPath: url.path) { return true }
        if hasSecurityScope && fm.fileExists(atPath: url.path) { return true }
        if (try? fm.contentsOfDirectory(atPath: url.path)) != nil { return true }
        var coordError: NSError?
        var readable = false
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { coordinated in
            readable = (try? fm.contentsOfDirectory(atPath: coordinated.path)) != nil || fm.fileExists(atPath: coordinated.path)
        }
        return readable
    }
}
