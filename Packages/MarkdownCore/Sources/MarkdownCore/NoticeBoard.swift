// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 后台出的错，排着队用横幅显示，不挡操作（ADR-007「弹窗和横幅」）。几个窗口共用一份，按先来后到放着，显示哪一条由各个窗口按轻重取：
//   · 出错的时候没有窗口就一直留着，哪个窗口显示出来哪个窗口有；窗口关了不会跟着丢；
//   · 同一件事只有一条，不刷屏。再来就是又出了一次，换成新的，看过没有重新算；
//   · 用户关掉，或者事情解决了（存进去了、文稿关了）才去掉。真的在窗口里露出来过才算看过。

import Foundation

public struct NoticeBoard<Subject: Hashable, Notice> {
    public struct Entry: Identifiable {
        public let id: UUID
        /// 说的是哪件事。
        public let subject: Subject
        public let notice: Notice
        public fileprivate(set) var isSeen = false
    }

    /// 先来的在前面。
    public private(set) var entries: [Entry] = []

    public init() {}

    public mutating func post(_ notice: Notice, about subject: Subject) {
        let entry = Entry(id: UUID(), subject: subject, notice: notice)
        if let index = entries.firstIndex(where: { $0.subject == subject }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
    }

    /// 在窗口里露出来了。头一回返回这一条，告诉报错的那一边「看过了」；再露出来、已经去掉的返回 nil。
    public mutating func markSeen(_ id: UUID) -> Entry? {
        guard let index = entries.firstIndex(where: { $0.id == id }), !entries[index].isSeen else { return nil }
        entries[index].isSeen = true
        return entries[index]
    }

    /// 用户关掉了。
    public mutating func dismiss(_ id: UUID) -> Entry? {
        entries.firstIndex { $0.id == id }.map { entries.remove(at: $0) }
    }

    /// 这件事解决了，没看过的也不用再说。
    public mutating func resolve(where isResolved: (Subject) -> Bool) {
        entries.removeAll { isResolved($0.subject) }
    }
}
