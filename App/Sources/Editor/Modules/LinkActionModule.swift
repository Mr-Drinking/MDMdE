// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 链接编辑菜单模块（ADR-008 / ADR-012）：
// 编辑器内点按、长按链接只放光标和选文字，方便直接修改；
// 当光标或选区落在链接上时，在 iOS 26+ editMenuForTextInRanges 菜单最前面加入「打开链接」与「拷贝链接」；
// 指向别的文稿、设置的链接另给一种打开方式：设置里默认在新标签页打开时给「在当前标签页中打开」，反之给「在新标签页中打开」。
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

        let copyAction = UIAction(title: "拷贝链接", image: UIImage(systemName: "link")) { _ in
            UIPasteboard.general.string = LinkAddress.copyable(urlString)
        }
        let destination = LinkDestination(href: urlString, in: "")
        // 页内 #锚点 仅在预览中跳转，编辑器内不提供无响应的「打开链接」。按 Unicode 标量认，理由见 `openMarkdownLink`。
        // 图片不能写斟酌自己的地址，开头写错的也不给：点了会叫人改对开头，改对了照样显示不出（为什么由「链接与引用」说）
        let isMisspelledImage = if case (.link(_, isImage: true), .misspelled) = (span.kind, destination) { true } else { false }
        if urlString.unicodeScalars.first == "#" || isMisspelledImage {
            return UIMenu(options: .displayInline, children: [copyAction])
        }

        var subtitle = urlString
        let symbol: String
        switch destination {
        case .external:
            let url = URL(string: urlString)
            switch url?.scheme?.lowercased() {
            case "http", "https":
                subtitle = url?.host() ?? urlString
                symbol = "safari"
            case "mailto": symbol = "envelope"
            case "tel": symbol = "phone"
            case "sms": symbol = "message"
            default: symbol = "arrow.up.forward.app"
            }
        case .settings: symbol = "gearshape"
        case .here, .path, .section, .misspelled, .unreachable: symbol = WorkspacePath.isFolderLink(urlString) ? "folder" : "doc.text"
        }

        let openAction = UIAction(title: "打开链接", subtitle: subtitle, image: UIImage(systemName: symbol)) { [onOpenLink] _ in
            onOpenLink(urlString, nil)
        }
        var children: [UIMenuElement] = [openAction]
        if let alternate = Self.alternateTabAction(for: urlString, onOpenLink: onOpenLink) { children.append(alternate) }
        children.append(copyAction)
        return UIMenu(options: .displayInline, children: children)
    }

    /// 指向别的文稿、设置的链接的另一种打开方式（和设置里的默认相反）。预览的链接长按菜单也用它。指着文件夹的没有：它在文件列表里打开。
    static func alternateTabAction(for link: String, onOpenLink: @escaping (String, Bool?) -> Void) -> UIAction? {
        // 是哪一种只看写法，不用知道写在哪一篇里
        switch LinkDestination(href: link, in: "") {
        case .external, .here, .section, .misspelled: return nil
        case .settings: break
        case .path, .unreachable: if WorkspacePath.isFolderLink(link) { return nil }
        }
        let defaultNewTab = SharedAppStore.storedOpenPlacement == .newTab
        let title = defaultNewTab ? "在当前标签页中打开" : "在新标签页中打开"
        let symbol = defaultNewTab ? "arrow.up.forward.square" : "plus.square.on.square"
        return UIAction(title: title, image: UIImage(systemName: symbol)) { _ in
            onOpenLink(link, !defaultNewTab)
        }
    }
}
