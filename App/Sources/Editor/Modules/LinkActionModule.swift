// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 链接编辑菜单模块（ADR-008 / ADR-012）：
// 编辑器内点按、长按链接只放光标和选文字，方便直接修改；
// 当光标或选区落在链接上时，在 iOS 26+ editMenuForTextInRanges 菜单最前面加入「打开链接」与「拷贝链接」。
// 直接查询 DocumentStructureModule 的旁路段落结构，不向文本存储写入链接属性，也不重复扫正则。

import MarkdownCore
import UIKit

final class LinkActionModule: EditorModule {
    private unowned let structure: DocumentStructureModule
    private let onOpenLink: (String) -> Void
    private let onCopyLink: (String) -> Void

    init(
        structure: DocumentStructureModule,
        onOpenLink: @escaping (String) -> Void,
        onCopyLink: @escaping (String) -> Void
    ) {
        self.structure = structure
        self.onOpenLink = onOpenLink
        self.onCopyLink = onCopyLink
    }

    func install() {}
    func teardown() {}

    func linkMenuGroup(for ranges: [NSValue]) -> UIMenu? {
        guard let selection = ranges.first?.rangeValue,
              let info = structure.parsedParagraph(containingDocumentLocation: selection.location)
        else { return nil }

        let localLocation = max(0, selection.location - info.paragraphRange.location)
        let localLength = min(selection.length, max(0, NSMaxRange(info.paragraphRange) - selection.location))
        let localSelection = NSRange(location: localLocation, length: localLength)

        guard let span = info.parsed.linkSpan(for: localSelection),
              let urlString = span.kind.linkURL,
              !urlString.isEmpty
        else { return nil }

        let isWebURL = urlString.hasPrefix("http://") || urlString.hasPrefix("https://") || urlString.hasPrefix("mailto:")
        let subtitle: String? = isWebURL ? (URL(string: urlString)?.host() ?? urlString) : urlString
        let symbol = isWebURL ? "safari" : "doc.text"

        let openAction = UIAction(title: "打开链接", subtitle: subtitle, image: UIImage(systemName: symbol)) { [onOpenLink] _ in
            onOpenLink(urlString)
        }
        let copyAction = UIAction(title: "拷贝链接", image: UIImage(systemName: "link")) { [onCopyLink] _ in
            UIPasteboard.general.string = urlString
            onCopyLink(urlString)
        }

        return UIMenu(options: .displayInline, children: [openAction, copyAction])
    }

    func editMenu(for ranges: [NSValue], suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let linkGroup = linkMenuGroup(for: ranges) else { return nil }
        return UIMenu(children: [linkGroup] + suggestedActions)
    }
}
