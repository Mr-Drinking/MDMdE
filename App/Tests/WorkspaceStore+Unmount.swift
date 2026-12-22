// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

@testable import MDMdE

extension WorkspaceStore {
    /// 测试里按名字移除外部文件夹，并等随后的重新扫描做完。App 里这两步由 `WindowModel.removeWorkspace` 做。
    func unmountExternalWorkspace(named name: String) async -> Bool {
        guard let id = workspace(named: name)?.id, unmountExternalWorkspace(id) else { return false }
        await rescanAllWorkspacesAsync()
        return true
    }
}
