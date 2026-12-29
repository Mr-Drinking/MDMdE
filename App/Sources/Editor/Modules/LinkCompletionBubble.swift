// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 写链接时列候选的气泡（LinkCompletionModule）：系统的弹出框，不带箭头，里面是一个 SwiftUI 列表。底、描边、阴影都是系统的，和文件面板
// 是同一种玻璃；摆在哪由 MarkdownCore 算。
//
// 放在自己的窗口里，和弹窗（DialogPresenter）一样，不挂在主窗口上：那里的常驻文件面板、设置随时会弹出收起，撞上了面板就再也不出来
// （docs/pitfalls/sheets-and-file-panel.md）。这个窗口不当键窗口，键盘一直归正文；气泡以外照样点得到下面。

import MarkdownCore
import SwiftUI
import UIKit

@MainActor
final class LinkCompletionBubble: NSObject, UIPopoverPresentationControllerDelegate {
    /// 每弹一次换一份：正在收的那个还留着原来的字，不会先空掉再淡出去。
    private(set) var content = LinkCompletionContent()
    var onChoose: (LinkCompletion.Row) -> Void = { _ in }
    /// 正要弹出来、弹好了，各报一次：这时才问得到系统把它摆在哪儿。
    var onPresent: () -> Void = {}
    private var window: BubbleWindow?
    private var host: UIHostingController<LinkCompletionList>?
    private(set) var frame = CGRect.zero
    /// 系统真的摆在哪儿。它自己也躲键盘，留得比我们算的多时会往上挪。还没弹出来为空。
    var realFrame: CGRect? {
        guard let host, host.viewIfLoaded?.window != nil else { return nil }
        return host.popoverPresentationController?.frameOfPresentedViewInContainerView
    }

    var isShown: Bool { host != nil }

    func show(in scene: UIWindowScene, at place: LinkCompletionBubblePlace, style: UIUserInterfaceStyle) {
        content.padding = place.padding
        if let host, let window {
            window.overrideUserInterfaceStyle = style
            window.isHidden = false
            guard place.frame != frame else { return }
            frame = place.frame
            // 一步到位：系统是先挪地方、再慢慢变大变小，中间会盖住正在写的那一行；边打边筛，也等不及它一次次动完
            UIView.performWithoutAnimation {
                move(host)
                window.layoutIfNeeded()
            }
            return
        }
        frame = place.frame
        content.onChoose = { [weak self] in self?.onChoose($0) }
        let window = BubbleWindow(windowScene: scene), root = UIViewController(), host = UIHostingController(rootView: LinkCompletionList(content: content))
        window.rootViewController = root
        window.windowLevel = .normal + 0.5
        window.overrideUserInterfaceStyle = style
        window.isHidden = false
        window.bubble = host.view
        (self.window, self.host) = (window, host)
        host.view.backgroundColor = .clear
        host.modalPresentationStyle = .popover
        if let popover = host.popoverPresentationController {
            popover.delegate = self
            popover.permittedArrowDirections = []
            popover.popoverLayoutMargins = .zero
            popover.sourceView = root.view
        }
        move(host)
        root.present(host, animated: true)
        let report = { [weak self, weak host] (_: any UIViewControllerTransitionCoordinatorContext) in
            if let self, self.host === host { onPresent() }
        }
        host.transitionCoordinator?.animate(alongsideTransition: report, completion: report)
    }

    /// 不带箭头的弹出框以给的地方为中心摆。
    private func move(_ host: UIViewController) {
        host.preferredContentSize = frame.size
        guard let popover = host.popoverPresentationController else { return }
        popover.sourceRect = CGRect(x: frame.midX, y: frame.midY, width: 0, height: 0)
        popover.containerView?.setNeedsLayout()
    }

    /// 那一行滚出去了，先藏起来，滚回来还在。
    var isCovered: Bool { window?.isHidden == true }
    func cover() { window?.isHidden = true }

    func hide(animated: Bool = true) {
        content = LinkCompletionContent()
        guard let window, let host else { return }
        (self.window, self.host) = (nil, nil)
        // 正在收的不再接点按；窗口等它收完才拿掉，下一个另开一个，不用等这一个
        window.bubble = nil
        guard animated, !window.isHidden else { return window.isHidden = true }
        host.dismiss(animated: true) { window.isHidden = true }
    }

    /// 手机上也是弹出框，不变成 sheet。
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }
}

private final class BubbleWindow: UIWindow {
    weak var bubble: UIView?

    override var canBecomeKey: Bool { false }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let bubble, bubble.window === self, bubble.bounds.contains(bubble.convert(point, from: self)) else { return nil }
        return super.hitTest(point, with: event) ?? self
    }
}

// MARK: - 列表

@Observable
final class LinkCompletionContent {
    fileprivate(set) var rows: [LinkCompletion.Row] = []
    /// 选中的是第几行。只剩「..」时没有选中的。
    fileprivate(set) var selected: Int?
    fileprivate(set) var rowHeight: CGFloat = 44
    fileprivate(set) var padding: CGFloat = 0
    /// 换过几次，后面接上来的不算。换了就从头看起。
    fileprivate(set) var revision = 0
    @ObservationIgnored var onChoose: (LinkCompletion.Row) -> Void = { _ in }

    /// 名字离四周的留白多远。
    static let titleInset = LinkCompletionRow.inset + LinkCompletionRow.iconWidth + LinkCompletionRow.spacing

    var selectedRow: LinkCompletion.Row? { selected.map { rows[$0] } }

    func update(_ rows: [LinkCompletion.Row], keepingSelection: Bool, rowHeight: CGFloat) {
        let kept = keepingSelection ? selectedRow.flatMap { row in rows.firstIndex { $0.id == row.id } } : nil
        self.rows = rows
        self.rowHeight = rowHeight
        // 「..」在最前面，默认不选它
        selected = kept ?? rows.firstIndex { $0.item.kind != .parent }
        if !keepingSelection { revision += 1 }
    }

    func select(_ index: Int) { selected = index }
}

struct LinkCompletionList: View {
    let content: LinkCompletionContent
    @State private var frame = Frame()

    /// 弹出框的外框。系统画它时，一个圆角要占 1.53 倍半径的高，只剩一行时放不下，就把圆角改小；报给里面的还是原来的
    /// （iOS 27.3 模拟器）。照着改过来，选中的那一行才和外框同心。
    nonisolated private struct Frame: Equatable, Sendable {
        var height: CGFloat = 0, cornerRadius: CGFloat = 0

        init() {}

        init(_ proxy: GeometryProxy) {
            height = proxy.size.height
            cornerRadius = min(proxy.concentricCornerRadii?.topLeading ?? 34, height / 2 / 1.528665)
        }
    }

    /// 从头看起。矮得连选中的那一行都露不出来（横屏手机，最前面还有「..」），就从选中的看起。
    private func showTop(_ proxy: ScrollViewProxy) {
        let selected = content.selected ?? 0, fits = frame.height >= CGFloat(selected + 1) * content.rowHeight + 2 * content.padding
        guard content.rows.indices.contains(selected) else { return }
        proxy.scrollTo(content.rows[fits ? 0 : selected].id, anchor: .top)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(content.rows.enumerated()), id: \.element.id) { index, row in
                        Button { content.onChoose(row) } label: { LinkCompletionRow(row: row) }
                            .buttonStyle(LinkCompletionRowStyle(
                                isSelected: index == content.selected, height: content.rowHeight, cornerRadius: max(0, frame.cornerRadius - content.padding)
                            ))
                            .accessibilityAddTraits(index == content.selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, content.padding)
            }
            // 上下的留白算安全区：滚到头一行、末一行时也留着，不贴着气泡的圆角
            .safeAreaPadding(.vertical, content.padding)
            .onChange(of: content.selected) { _, index in
                if let index, content.rows.indices.contains(index) { proxy.scrollTo(content.rows[index].id) }
            }
            .onGeometryChange(for: Frame.self) { Frame($0) } action: { frame = $0 }
            .onChange(of: [CGFloat(content.revision), frame.height], initial: true) { showTop(proxy) }
        }
    }
}

private struct LinkCompletionRowStyle: ButtonStyle {
    let isSelected: Bool
    let height, cornerRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        // 和弹出框的外框同心
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        configuration.label
            .padding(.horizontal, LinkCompletionRow.inset)
            .frame(height: height)
            .background(isSelected || configuration.isPressed ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear), in: shape)
            .contentShape([.interaction, .hoverEffect], shape)
            .hoverEffect(.highlight)
    }
}

private struct LinkCompletionRow: View {
    static let inset: CGFloat = 12, iconWidth: CGFloat = 26, spacing: CGFloat = 10

    let row: LinkCompletion.Row

    var body: some View {
        HStack(spacing: Self.spacing) {
            // 图标那一列不加宽，宽度留给名字：再大一档图标就压到名字上
            icon.fixedSize().dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: Self.iconWidth)
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Spacer(minLength: 0)
            if let source = row.item.source {
                Text(source)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            if row.item.kind == .folder {
                // 选了它还会接着列它里面的
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(Color.primary)
    }

    /// 图标同文件列表，标题同大纲。
    @ViewBuilder private var icon: some View {
        switch row.item.kind {
        case .parent: Image(systemName: "arrow.turn.left.up").foregroundStyle(Color.accentColor).accessibilityLabel("上一级")
        case .folder: Image(systemName: "folder").foregroundStyle(Color.accentColor).accessibilityLabel("文件夹")
        case .file: Image(systemName: WorkspaceStore.isEditableTextFile(named: row.item.title) ? "doc.text" : "doc").accessibilityHidden(true)
        case .heading(let level):
            Text("H\(level)").font(.subheadline.weight(.semibold).monospacedDigit()).accessibilityLabel("\(level)级标题")
        case .anchor: Image(systemName: "number").accessibilityLabel("锚点")
        }
    }

    /// 对上的字加粗。
    private var title: AttributedString {
        let name = row.item.title as NSString
        var title = AttributedString(), end = 0
        func add(_ range: Range<Int>, isMatched: Bool) {
            var part = AttributedString(name.substring(with: NSRange(range)))
            if isMatched {
                part.inlinePresentationIntent = .stronglyEmphasized
                part.foregroundColor = .accentColor
            }
            title += part
        }
        for range in row.matched {
            add(end..<range.lowerBound, isMatched: false)
            add(range, isMatched: true)
            end = range.upperBound
        }
        add(end..<name.length, isMatched: false)
        return title
    }
}
