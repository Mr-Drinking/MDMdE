// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import XCTest

final class PreviewModeTests: XCTestCase {
    /// 选了并排但放不下时，和选了预览一样只显示预览。
    func testShowsPreviewOnlyWhenSplitDoesNotFit() {
        let modes: [DocDisplay] = [.edit, .preview, .split]
        XCTAssertEqual(modes.map { $0.showsPreviewOnly(allowsSplit: true) }, [false, true, false])
        XCTAssertEqual(modes.map { $0.showsPreviewOnly(allowsSplit: false) }, [false, true, true])
    }
}
