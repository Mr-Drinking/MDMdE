// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore
import Observation

/// 「链接与引用」面板（`LinksSheet`）里列的东西：一篇里断了的链接，和引用它的文稿。
///
/// 两样各查各的，面板开着时文件列表换过就再查一遍：别的窗口里改了名、删掉的跟着变，刚扫到的也算进来。
/// 用它的任务取消了就停。
@Observable
final class LinksPanel {
    enum Check: Equatable {
        case running
        /// 没下载、读不出、算不出来，或者查的途中和原件断开了。
        case unavailable
        case done(LinkCheck.Report)
    }

    private(set) var check = Check.running
    private(set) var references = Backlinks.Report()
    /// 头一遍还没找完。
    private(set) var isSearching = true

    /// 查一篇里的断链。`tab` 是在哪一页上打开的面板，查那一页；从文件列表里打开的为空，打开着就用编辑器里的字，没打开就读盘。
    /// 还没载入完的等它；打不开的，等它重新打开。正文改了也再查一遍。
    func checkLinks(in path: WorkspacePath, tab: UUID?, window: WindowModel) async {
        check = .running
        while !Task.isCancelled {
            // 每一遍都重新取：所在的文件夹扫到以后才有会话，出错重开以后也可能换了一个
            let session = if let tab { window.menuSession(for: path, inTab: tab) } else { Self.openSession(for: path, in: window) }
            let page = Page(path, session, in: window)
            if page.isOpening {
                check = .running
            } else {
                let report: LinkCheck.Report? = if let session {
                    page.isLoaded ? await window.shared.linkReport(for: session) : nil
                } else {
                    tab == nil ? await window.shared.linkReport(ofUnopened: path) : nil
                }
                guard !Task.isCancelled else { return }
                check = report.map(Check.done) ?? .unavailable
            }
            // 和开始时比，查的途中变了的也算。没打开的，在别的窗口打开了就换成那边正在写的
            for await now in Observations({ Page(path, tab == nil ? Self.openSession(for: path, in: window) : session, in: window) })
            where now != page { break }
        }
    }

    /// 这一篇此刻打开着的会话，哪个窗口的都行。打开、关掉都看得见。
    private static func openSession(for path: WorkspacePath, in window: WindowModel) -> DocumentSession? {
        _ = window.sessions.openedSessionRevision
        return window.sessions.existingSession(for: path)
    }

    /// 断链照着这些算，哪样变了就再查。
    private struct Page: Equatable {
        let listing: Listing
        let session: SessionID?
        /// 正在打开，会自己好。
        let isOpening: Bool
        var isLoaded = false, isOldPage = false, textRevision = 0

        init(_ path: WorkspacePath, _ session: DocumentSession?, in window: WindowModel) {
            listing = Listing(path, in: window.store)
            self.session = session?.id
            if let session, !session.isClosed {
                isOpening = !session.isLoaded && session.loadError == nil
                isLoaded = session.isLoaded
                isOldPage = session.isDetached || session.isFrozen
                textRevision = session.textRevision
            } else {
                isOpening = switch window.placeholder(for: path) {
                case .working, .connectingICloud, .openingFolder: true
                case .iCloudUnavailable, .iCloudRecovered, .unreadable, .missing: false
                }
            }
        }
    }

    /// 找引用 `target` 的文稿。头一遍找到一点列一点；文件列表换了再找的，找完才换上，不闪。
    func findReferences(to target: WorkspacePath, in shared: SharedAppStore) async {
        isSearching = true
        var last: Listing?
        for await listing in Observations({ Listing(target, in: shared.store) }) where listing != last {
            // 上一遍还看不到那里有哪些文稿，没找到的不算数，从头列
            let startsOver = last?.isKnown != true
            // 别处刚扫到的，里面也可能有引用它的：找完以前不能说没有
            if startsOver || last?.unlisted.contains(where: { $0.value == .waiting && listing.unlisted[$0.key] != .waiting }) == true { isSearching = true }
            last = listing
            var latest = Backlinks.Report()
            await shared.findBacklinks(to: target) { found in
                latest = found
                if startsOver { references = found }
            }
            guard !Task.isCancelled else { return }
            references = latest
            // 文件列表还没读完的会自己来，接着等，不说没有
            isSearching = listing.stage == .waiting
        }
    }

    /// 文件列表换过几次，齐不齐。链接两头可能不在一处：`stage` 是这个文件所在的那一份的，别处的只看变没变。
    private struct Listing: Equatable {
        let revision: Int
        let stage: DataStage
        let unlisted: [IndexPart: DataStage]
        var isKnown: Bool { stage == .complete || stage == .incomplete }

        init(_ path: WorkspacePath, in store: WorkspaceStore) {
            revision = store.indexRevision
            stage = store.stage(of: store.indexPart(of: path))
            unlisted = store.unlistedStages
        }
    }
}
