// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import UIKit
import XCTest
@testable import MDMdE

@MainActor
final class ViewSearchTests: XCTestCase {
    /// 埋得再深，每个视图也只看一遍：地址栏的输入框在第十八层，每深一层多算一倍的话，打着字转屏就会卡一下。
    func testADeepViewIsFoundWithoutLookingTwice() {
        let field = UITextField()
        var root: UIView = field
        for _ in 0..<18 {
            let parent = UIView()
            for view in [UIView(), root, UIView()] { parent.addSubview(view) }
            root = parent
        }
        var seen: [ObjectIdentifier] = []
        let found = root.firstInTree { view in
            seen.append(ObjectIdentifier(view))
            return view as? UITextField
        }
        XCTAssertIdentical(found, field)
        XCTAssertEqual(seen.count, Set(seen).count)
        // 一路上的十八层，每层排在前面的那一个，再加它自己
        XCTAssertEqual(seen.count, 18 * 2 + 1)
        XCTAssertNil(root.firstInTree { $0 as? UISwitch })
    }
}
