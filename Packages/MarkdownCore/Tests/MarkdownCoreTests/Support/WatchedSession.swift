// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

@testable import MarkdownCore

/// 文件变化通知、系统自行重读、重扫都会让会话自己排检查，用例手里没有那些任务，在这里记下来。
@available(macOS 14, iOS 17, *)
@MainActor
class WatchedSession: DocumentSessionCore {
    private var checks: [Task<Void, Never>] = []

    @discardableResult
    override func scheduleExternalModificationCheck(force: Bool = false) -> Task<Void, Never> {
        let check = super.scheduleExternalModificationCheck(force: force)
        checks.append(check)
        return check
    }

    /// 核对会话读没读到以前，等已经排上的检查做完。拿着任务等，不靠让出几拍：让出和叫醒都绕后台线程，谁先回到主线程说不准。
    /// 不另外叫它查一次：会话漏了没查的，会被那一次补上，就测不出来了。还有读盘停着的时候不能用，会一直等。
    func waitForChecks() async {
        while !checks.isEmpty { await checks.removeFirst().value }
    }
}
