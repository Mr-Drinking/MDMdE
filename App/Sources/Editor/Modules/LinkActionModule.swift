// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 链接编辑菜单模块（ADR-008 / ADR-012）：
// 编辑器内点按、长按链接只放光标和选文字，方便直接修改；
// 当光标或选区落在链接上时，在 iOS 26+ editMenuForTextInRanges 菜单最前面加入「打开链接」与「拷贝链接」；
// 指向别的文稿的链接另给一种打开方式：设置里默认在新标签页打开时给「在当前标签页中打开」，反之给「在新标签页中打开」。
// 直接查询 DocumentStructureModule 的旁路段落结构，不向文本存储写入链接属性，也不重复扫正则。

import MarkdownCore
import UIKit

final class LinkActionModule: EditorModule {
    private unowned let structure: DocumentStructureModule
    /// 第二个参数：在不在新标签页打开，nil 按设置
    private let onOpenLink: (String, Bool?) -> Void

    init(
        structure: DocumentStructureModule,
        onOpenLink: @escaping (String, Bool?) -> Void
    ) {
        self.structure = structure
        self.onOpenLink = onOpenLink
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
            onOpenLink(urlString, nil)
        }
        let copyAction = UIAction(title: "拷贝链接", image: UIImage(systemName: "link")) { _ in
            UIPasteboard.general.string = urlString
        }
        var children: [UIMenuElement] = [openAction]
        if !isWebURL && !urlString.hasPrefix("tel:") && !urlString.hasPrefix("sms:") {
            children.append(Self.alternateTabAction(for: urlString, onOpenLink: onOpenLink))
        }
        children.append(copyAction)
        return UIMenu(options: .displayInline, children: children)
    }

    /// 指向别的文稿的链接的另一种打开方式（和设置里的默认相反）。预览的链接长按菜单也用它。
    static func alternateTabAction(for link: String, onOpenLink: @escaping (String, Bool?) -> Void) -> UIAction {
        let defaultNewTab = SharedAppStore.opensFileLinksInNewTabSetting
        let title = defaultNewTab ? "在当前标签页中打开" : "在新标签页中打开"
        let symbol = defaultNewTab ? "arrow.up.forward.square" : "plus.square.on.square"
        return UIAction(title: title, image: UIImage(systemName: symbol)) { _ in
            onOpenLink(link, !defaultNewTab)
        }
    }

    func editMenu(for ranges: [NSValue], suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let linkGroup = linkMenuGroup(for: ranges) else { return nil }
        return UIMenu(children: [linkGroup] + suggestedActions)
    }
}
