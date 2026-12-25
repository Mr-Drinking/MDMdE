// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
@testable import MarkdownCore

extension String.Encoding {
    static var gb18030: Self { LegacyEncoding.gb18030.encoding }
    static var big5: Self { LegacyEncoding.big5.encoding }
}

extension DocumentEncoding {
    enum Kind { case utf8, legacy, damaged, undetermined }

    /// 只看是哪一类，不看认成哪种编码。
    var kind: Kind {
        switch self {
        case .utf8: .utf8
        case .legacy: .legacy
        case .damaged: .damaged
        case .undetermined: .undetermined
        }
    }
}

@available(macOS 14, iOS 17, *)
extension DocumentSessionCore {
    /// 横幅上的「转为UTF-8并编辑」：照现在显示的那种编码转。
    @discardableResult
    func convertShownText() async -> ConversionOutcome {
        await convertToUTF8AndEdit(from: encoding.shownAs ?? "")
    }
}
