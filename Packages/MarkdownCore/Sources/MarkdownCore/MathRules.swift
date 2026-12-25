// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 哪些算公式，照预览的 `Web/Preview/src/markdown.mjs`（`mathPlugin`），改一边就改另一边。
// 独占几行的在 `CodeBlockMap`，夹在字里的在 `InlineParser`；两边的测试共用 scripts/gen-math-fixtures.mjs 从预览取的答案。

import Foundation

enum MathRules {
    /// 独占几行的公式怎么开头。
    enum BlockOpener: Hashable {
        case dollars
        case bracket
        /// 不带 `$` 的 `\begin{…}`，花括号里的名字。
        case environment(String)
    }

    /// 可以不带 `$` 直接写的环境。同预览的 `BARE_MATH_ENVS`。
    static let bareEnvironments: Set<String> = [
        "equation", "equation*", "align", "align*", "aligned", "alignat", "alignat*",
        "gather", "gather*", "gathered", "multline", "multline*", "eqnarray", "eqnarray*",
        "flalign", "flalign*", "split", "cases", "dcases", "rcases",
        "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix",
        "CD", "subequations", "empheq",
    ]

    /// JavaScript 的 `trim()` 去掉的那些。系统的空白集合多一个 U+0085、U+200B，少一个 U+FEFF。
    static func isTrimmed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }
}
