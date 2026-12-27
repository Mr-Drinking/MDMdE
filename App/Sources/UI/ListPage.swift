// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 铺成一整页的分组列表：起始页（StartPageView.swift）和设置（SettingsPage.swift）共用的摆法、宿主和横幅。

import MarkdownCore
import SwiftUI
import UIKit

/// 四周要让开多少。
struct ListPageInsets {
    /// 卡片离屏幕左右边多远，连同安全区。搜索结果用同一份，点顶栏前后卡片在同一处。
    let cardMargins: EdgeInsets
    let chromeTop: CGFloat
    /// 横幅占掉多少，没有是 0。
    let notice: CGFloat
    let chromeBottom: CGFloat
    let topSafeArea: CGFloat
    let bottomSafeArea: CGFloat
}

extension View {
    /// `avoidsKeyboard`：里面有输入框，列表让开键盘。别的不让，不然点开地址栏时底下的列表跟着退缩。
    func listPage(_ insets: ListPageInsets, avoidsKeyboard: Bool = false) -> some View {
        // 顶栏和横幅分开让：顶栏用安全区，写进内容边距的话，停在最顶时系统也当成滚到了顶栏底下，大标题的字顶被虚化糊掉；
        // 横幅用内容边距，写进安全区的话，它出来、收起时，滚到中间的内容会跟着跳
        safeAreaPadding(.top, insets.topSafeArea + insets.chromeTop)
            .contentMargins(.top, insets.notice, for: .scrollContent)
            .contentMargins(.bottom, insets.bottomSafeArea + insets.chromeBottom + 24, for: .scrollContent)
            .contentMargins(.horizontal, insets.cardMargins, for: .scrollContent)
            .ignoresSafeArea(avoidsKeyboard ? .container : [.container, .keyboard], edges: [.top, .bottom])
            .scrollEdgeEffectStyle(.soft, for: .top)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }
}

/// 单独装一个控制器，总览的缩略图才拍得到这一页，拍到的没有顶栏、底栏。
final class ListPageController: UIHostingController<AnyView> {
    /// 翻到了哪里：窗口上沿对着哪一行，在它里面往下多少。
    struct Position {
        let row: IndexPath
        let offset: CGFloat
    }

    /// 列表头一次排好时滚到这里。
    var position: Position?
    /// 离开时翻到了哪里，在最顶上为 nil。
    var onLeave: ((Position?) -> Void)?
    /// 手指按下、滚动、松手、停稳，顶栏跟着收放（ScrollChrome.swift）。侧滑时垫底的那一页不给。
    var onScroll: ((ScrollChromeSample) -> Void)?

    init(_ page: some View, in model: WindowModel, avoidsKeyboard: Bool = false) {
        super.init(rootView: AnyView(EmptyView()))
        rootView = root(page, in: model)
        // 上下的安全区由列表自己忽略，卡片离边多远从屏幕边算起（`ListPageInsets.cardMargins`）；留着左右的，横屏时系统才会让滚动条避开刘海
        safeAreaRegions = avoidsKeyboard ? .all : .container
        overrideUserInterfaceStyle = model.editorPreferences.theme.uiStyle
        view.backgroundColor = .systemGroupedBackground
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 系统的列表底下是它。还没生成时为 nil。
    var list: UICollectionView? {
        func find(in view: UIView) -> UICollectionView? { view as? UICollectionView ?? view.subviews.lazy.compactMap(find).first }
        if knownList?.window == nil { knownList = find(in: view) }
        return knownList
    }

    private weak var knownList: UICollectionView?

    /// 露面时（`viewIsAppearing`）还没有列表，SwiftUI 随后才生成它。
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let position, let list, list.numberOfSections > 0 else { return }
        self.position = nil
        list.layoutIfNeeded()
        guard position.row.section < list.numberOfSections, position.row.item < list.numberOfItems(inSection: position.row.section) else { return }
        // 没排过的行高度是估的，不能直接照原来的距离滚：先滚到那一行，排好了再对准
        list.scrollToItem(at: position.row, at: .top, animated: false)
        list.layoutIfNeeded()
        guard let row = list.layoutAttributesForItem(at: position.row)?.frame else { return }
        let insets = list.adjustedContentInset, bottom = list.contentSize.height + insets.bottom - list.bounds.height
        list.contentOffset.y = max(-insets.top, min(bottom, row.minY + position.offset - insets.top))
    }

    /// 滚动条的上端跟着顶栏的下沿走。平常照安全区停在顶栏展开时的下沿，顶栏收矮了往上挪这么多。
    func moveScrollIndicator(below top: CGFloat) {
        guard let list else { return }
        let inset = top - list.safeAreaInsets.top
        if abs(list.verticalScrollIndicatorInsets.top - inset) > 0.5 { list.verticalScrollIndicatorInsets.top = inset }
    }

    /// 此刻翻到了哪里，在最顶上为 nil。
    var currentPosition: Position? {
        guard let list else { return nil }
        let top = list.contentOffset.y + list.adjustedContentInset.top
        let row = top > 1 ? list.indexPathsForVisibleItems.sorted().first { list.layoutAttributesForItem(at: $0).map { $0.frame.maxY > top } == true } : nil
        return row.flatMap { row in list.layoutAttributesForItem(at: row).map { Position(row: row, offset: top - $0.frame.minY) } }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if list != nil { onLeave?(currentPosition) }
    }

    func display(_ page: some View, in model: WindowModel) {
        overrideUserInterfaceStyle = model.editorPreferences.theme.uiStyle
        rootView = root(page, in: model)
    }

    private func root(_ page: some View, in model: WindowModel) -> AnyView {
        AnyView(
            page
                // 列表的代理是 SwiftUI 自己的，换不得，滚到哪儿由它来说；数从列表上现读，和文稿页一个口径
                .onScrollPhaseChange { [weak self] old, new in self?.scrollPhaseChanged(from: old, to: new) }
                .onScrollGeometryChange(for: CGFloat.self, of: \.contentOffset.y) { [weak self] _, _ in self?.reportScroll(.scrolled) }
                .environment(model)
                .preferredColorScheme(model.editorPreferences.theme.colorScheme)
        )
    }

    private func scrollPhaseChanged(from old: ScrollPhase, to new: ScrollPhase) {
        switch new {
        case .interacting: reportScroll(.dragBegan)
        case .decelerating: reportScroll(.dragEnded)
        case .idle:
            if old == .interacting { reportScroll(.dragEnded) }
            reportScroll(.scrollEnded)
        case .tracking, .animating: break
        }
    }

    private func reportScroll(_ phase: ScrollChromeSample.Phase) {
        guard let onScroll, let list else { return }
        onScroll(ScrollChromeSample(phase, scrollView: list))
    }
}

/// 「iCloud已恢复」的横幅。放在标题区，不当成一行：列表的行都照圆角卡片裁，横幅玻璃的描边和阴影会被切掉。
struct ICloudRecoverySection: View {
    @Environment(WindowModel.self) private var model

    var body: some View {
        if model.shared.isICloudRecoveredAwaitingReload {
            Section {} header: {
                ICloudRecoveryBannerView()
                    .font(.body)
                    .textCase(nil)
                    .listRowInsets(EdgeInsets())
            }
            .listSectionSpacing(14)
        }
    }
}
