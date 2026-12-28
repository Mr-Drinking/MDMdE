// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import MarkdownCore
@testable import MDMdE

extension WorkspaceStore {
    /// 测试里当场看一眼磁盘上的正文。App 里用 `loadText`，在后台等。
    func readTextFromDisk(at path: WorkspacePath) -> String? {
        guard !isCloudOnlyFile(path), let url = url(for: path), let data = try? Data(contentsOf: url) else { return nil }
        return DecodedDocumentText(decoding: data).text
    }
}
