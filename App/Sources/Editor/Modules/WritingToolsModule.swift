// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 写作工具排除范围模块（ADR-008 / ADR-012）：
// 将围栏代码块与 YAML Frontmatter 区间排除在 Apple 写作工具改写/校对范围之外。

import UIKit

final class WritingToolsModule: EditorModule {
    private unowned let structure: DocumentStructureModule

    init(structure: DocumentStructureModule) {
        self.structure = structure
    }

    func install() {}
    func teardown() {}

    func ignoredRanges(in enclosingRange: NSRange) -> [NSValue] {
        structure.codeBlockRanges.compactMap { range in
            let overlap = NSIntersectionRange(range, enclosingRange)
            return overlap.length > 0 ? NSValue(range: overlap) : nil
        }
    }
}
