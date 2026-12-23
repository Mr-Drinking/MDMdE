// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

@testable import MarkdownCore

extension SessionPool {
    /// 照横幅上的「关闭标签页」放弃一篇，等它收完尾离开会话池。没核准的（版本旧了、别处正在关）什么都不动。
    func discardAndWait(id: SessionID, revision: Int) async {
        guard let session = session(id: id),
              discardNow(id: id, revision: revision, text: session.currentText, willClose: {}) else { return }
        while self.session(id: id) === session { await Task.yield() }
    }
}
