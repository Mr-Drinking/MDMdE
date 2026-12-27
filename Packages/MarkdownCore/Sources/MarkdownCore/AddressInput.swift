// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation

/// 地址栏里写的一串字：开头是哪一处，后面是那里面的路径。只认`Local://`、`iCloud://`、`External://`、`Settings://`（作者定）。
public struct AddressInput: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        case files(WorkspaceDisplayScope)
        case settings
    }

    /// 没写开头的为空：文稿几处都找，设置一定要写。
    public let place: Place?
    public let path: String

    public init(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let places = [WorkspaceDisplayScope.workspace, .iCloud, .external].map { ($0.prefix, Place.files($0)) } + [(SettingsMap.prefix, .settings)]
        for (prefix, place) in places {
            // 中文键盘打出来的冒号是全角的，也认
            guard let head = text.range(of: prefix, options: [.anchored, .caseInsensitive, .widthInsensitive]) else { continue }
            self.place = place
            path = String(text[head.upperBound...]).trimmingCharacters(in: .whitespaces)
            return
        }
        place = nil
        path = text
    }
}
