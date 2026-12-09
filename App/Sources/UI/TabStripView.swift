// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 宽屏、横屏的 Safari 式标签栏（docs/safari-tabs.md）。
// 用 UIKit 写：系统的可交互玻璃（UIGlassEffect.isInteractive）包一个横向 UICollectionView。
//   · 按下标签栏，整条玻璃有系统的回弹（作者指出 SwiftUI 版按下去没有弹力）；
//   · 长按菜单、拖动时其他标签让位、松手后落回空位，都由 UICollectionView 现成的拖放和菜单完成。
//     SwiftUI 的 .reorderable() 加上 .contextMenu 时，松手那一下拖着的标签会缩成一个点再冒出来（模拟器录屏，2026-12-10）；
//   · 标签少时等宽铺满，每个窄到 148pt 后不再压缩，改为横向滚动；
//   · 分割线只画在两个未选中的标签之间，选中标签两侧和最后一个后面不画（同 Safari）。

import MarkdownCore
import SwiftUI
import UIKit

struct TabStripView: View {
    @Environment(WindowModel.self) private var model
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var barHeight: CGFloat {
        verticalSizeClass == .compact ? 32 : 36
    }

    var body: some View {
        let items = model.tabs.map { tab in
            TabStripItem(id: tab.id, title: model.title(of: tab), symbol: model.kind(of: tab).symbol)
        }
        TabStripBar(
            items: items,
            selectedID: model.selectedID,
            compact: verticalSizeClass == .compact,
            onSelect: { model.selectTab($0) },
            onClose: { id in
                withAnimation(.snappy(duration: 0.22)) { model.closeTab(id) }
            },
            onCloseOthers: { id in
                withAnimation(.snappy(duration: 0.22)) { model.closeOtherTabs(except: id) }
            },
            onMove: { id, before in
                model.reorderTabs(sources: [id], before: before)
            }
        )
        .frame(height: barHeight)
        // 与 WideTopBar 的 .padding(.horizontal, 14) 左右对齐
        .padding(.horizontal, 14)
        .opacity(appearsActive ? 1.0 : 0.65)
    }
}

struct TabStripItem: Hashable {
    let id: UUID
    let title: String
    let symbol: String
}

private struct TabStripBar: UIViewRepresentable {
    let items: [TabStripItem]
    let selectedID: UUID
    let compact: Bool
    let onSelect: (UUID) -> Void
    let onClose: (UUID) -> Void
    let onCloseOthers: (UUID) -> Void
    let onMove: (_ id: UUID, _ before: UUID?) -> Void

    func makeUIView(context: Context) -> TabStripUIView {
        TabStripUIView()
    }

    func updateUIView(_ view: TabStripUIView, context: Context) {
        view.onSelect = onSelect
        view.onClose = onClose
        view.onCloseOthers = onCloseOthers
        view.onMove = onMove
        view.update(items: items, selectedID: selectedID, compact: compact)
    }
}

final class TabStripUIView: UIView, UICollectionViewDelegate, UICollectionViewDelegateFlowLayout,
    UICollectionViewDragDelegate, UICollectionViewDropDelegate
{
    var onSelect: (UUID) -> Void = { _ in }
    var onClose: (UUID) -> Void = { _ in }
    var onCloseOthers: (UUID) -> Void = { _ in }
    var onMove: (UUID, UUID?) -> Void = { _, _ in }

    /// 标签最窄的宽度：再多就不压缩，改为横向滚动。
    static let minimumItemWidth: CGFloat = 148
    /// 选中胶囊、拖动预览与外面玻璃之间留的缝，两层圆角同心。
    static let inset: CGFloat = 2

    private let glassView: UIVisualEffectView = {
        let glass = UIGlassEffect(style: .regular)
        glass.isInteractive = true
        let view = UIVisualEffectView(effect: glass)
        view.cornerConfiguration = .capsule()
        return view
    }()
    private let layout = UICollectionViewFlowLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var dataSource: UICollectionViewDiffableDataSource<Int, UUID>!

    private var itemsByID: [UUID: TabStripItem] = [:]
    private var order: [UUID] = []
    private var selectedID: UUID?
    private var compact = false
    private var lastLaidOutWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        addSubview(glassView)
        glassView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        layout.sectionInset = UIEdgeInsets(top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)

        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.alwaysBounceHorizontal = false
        collectionView.cornerConfiguration = .capsule()
        collectionView.clipsToBounds = true
        collectionView.delegate = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.reorderingCadence = .immediate
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: glassView.contentView.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: glassView.contentView.trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: glassView.contentView.topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: glassView.contentView.bottomAnchor),
        ])

        let registration = UICollectionView.CellRegistration<TabStripCell, UUID> { [weak self] cell, indexPath, id in
            self?.configure(cell, id: id, index: indexPath.item)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastLaidOutWidth) > 0.5 {
            lastLaidOutWidth = bounds.width
            layout.invalidateLayout()
            DispatchQueue.main.async { [weak self] in self?.scrollToSelected(animated: false) }
        }
    }

    func update(items: [TabStripItem], selectedID: UUID, compact: Bool) {
        let newOrder = items.map(\.id)
        let newItems = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let orderChanged = newOrder != order
        let contentChanged = newItems != itemsByID
        let selectionChanged = selectedID != self.selectedID
        let compactChanged = compact != self.compact

        itemsByID = newItems
        self.selectedID = selectedID
        self.compact = compact

        if orderChanged {
            let countChanged = newOrder.count != order.count
            order = newOrder
            var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
            snapshot.appendSections([0])
            snapshot.appendItems(newOrder)
            if countChanged {
                layout.invalidateLayout()
            }
            dataSource.apply(snapshot, animatingDifferences: window != nil)
        }
        if contentChanged || selectionChanged || compactChanged || orderChanged {
            refreshVisibleCells(animated: selectionChanged && window != nil)
        }
        if compactChanged {
            layout.invalidateLayout()
        }
        if selectionChanged || orderChanged {
            DispatchQueue.main.async { [weak self] in self?.scrollToSelected(animated: true) }
        }
    }

    private func refreshVisibleCells(animated: Bool) {
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: indexPath) as? TabStripCell,
                  let id = dataSource.itemIdentifier(for: indexPath)
            else { continue }
            if animated {
                UIView.transition(with: cell, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                    self.configure(cell, id: id, index: indexPath.item)
                }
            } else {
                configure(cell, id: id, index: indexPath.item)
            }
        }
    }

    private func configure(_ cell: TabStripCell, id: UUID, index: Int) {
        guard let item = itemsByID[id] else { return }
        let isSelected = id == selectedID
        // 分割线只在两个未选中的标签之间
        let nextIsSelected = index + 1 < order.count && order[index + 1] == selectedID
        let showsDivider = index + 1 < order.count && !isSelected && !nextIsSelected
        cell.configure(
            item: item,
            isSelected: isSelected,
            showsDivider: showsDivider,
            compact: compact,
            onClose: { [weak self] in self?.onClose(id) }
        )
        cell.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "关闭标签页") { [weak self] _ in
                self?.onClose(id)
                return true
            },
        ]
    }

    private func scrollToSelected(animated: Bool) {
        guard let selectedID,
              let indexPath = dataSource.indexPath(for: selectedID),
              collectionView.contentSize.width > collectionView.bounds.width + 1
        else { return }
        collectionView.scrollToItem(at: indexPath, at: .centeredHorizontally, animated: animated)
    }

    // MARK: 尺寸：先等宽压缩，到最窄后横向滚动

    func collectionView(
        _ collectionView: UICollectionView,
        layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        let inner = max(0, collectionView.bounds.width - Self.inset * 2)
        let height = max(0, collectionView.bounds.height - Self.inset * 2)
        let count = CGFloat(max(order.count, 1))
        let width = max(min(Self.minimumItemWidth, inner), inner / count)
        return CGSize(width: floor(width * 2) / 2, height: height)
    }

    // MARK: 点按

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        onSelect(id)
    }

    // MARK: 长按菜单：只有「关闭标签页」「关闭其他标签页」（作者定，2026-12-09）

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1,
              let indexPath = indexPaths.first,
              let id = dataSource.itemIdentifier(for: indexPath)
        else { return nil }
        let count = order.count
        return UIContextMenuConfiguration(identifier: id as NSUUID, previewProvider: nil) { [weak self] _ in
            var actions: [UIMenuElement] = [
                UIAction(title: "关闭标签页", image: UIImage(systemName: "xmark"), attributes: .destructive) { _ in
                    self?.onClose(id)
                },
            ]
            if count > 1 {
                actions.append(UIAction(title: "关闭其他标签页", image: UIImage(systemName: "xmark.square"), attributes: .destructive) { _ in
                    self?.onCloseOthers(id)
                })
            }
            return UIMenu(children: actions)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        targetedPreview(at: indexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        targetedPreview(at: indexPath)
    }

    private func targetedPreview(at indexPath: IndexPath) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        return UITargetedPreview(view: cell, parameters: capsulePreviewParameters(for: cell.bounds))
    }

    private func capsulePreviewParameters(for bounds: CGRect) -> UIDragPreviewParameters {
        let parameters = UIDragPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: bounds, cornerRadius: bounds.height / 2)
        // 抬起来的标签垫一块不透明底，像 Safari 一样是一枚完整的胶囊
        parameters.backgroundColor = .systemBackground
        return parameters
    }

    // MARK: 拖动重排（其他标签让位、松手落回空位都由系统做）

    func collectionView(
        _ collectionView: UICollectionView,
        itemsForBeginning session: UIDragSession,
        at indexPath: IndexPath
    ) -> [UIDragItem] {
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = id
        return [item]
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool {
        true
    }

    func collectionView(_ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        return capsulePreviewParameters(for: cell.bounds)
    }

    func collectionView(_ collectionView: UICollectionView, dropPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        return capsulePreviewParameters(for: cell.bounds)
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession != nil
    }

    func collectionView(
        _ collectionView: UICollectionView,
        dropSessionDidUpdate session: UIDropSession,
        withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard session.localDragSession != nil, collectionView.hasActiveDrag else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let dropItem = coordinator.items.first,
              let sourceIndexPath = dropItem.sourceIndexPath,
              let id = dropItem.dragItem.localObject as? UUID,
              let destination = coordinator.destinationIndexPath
        else { return }
        var newOrder = order
        newOrder.remove(at: sourceIndexPath.item)
        let target = min(destination.item, newOrder.count)
        newOrder.insert(id, at: target)
        order = newOrder

        var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
        snapshot.appendSections([0])
        snapshot.appendItems(newOrder)
        dataSource.apply(snapshot, animatingDifferences: false)
        coordinator.drop(dropItem.dragItem, toItemAt: IndexPath(item: target, section: 0))
        refreshVisibleCells(animated: false)

        let before = target + 1 < newOrder.count ? newOrder[target + 1] : nil
        onMove(id, before)
    }
}

/// 标签栏的一格：图标和标题居中；选中时铺一块白色胶囊，左边有关闭按钮；右边是分割线。
private final class TabStripCell: UICollectionViewCell {
    private let selectedCapsule = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let stack = UIStackView()
    private let closeButton = UIButton(type: .system)
    private let divider = UIView()
    private var onClose: () -> Void = {}
    private var stackLeading: NSLayoutConstraint!
    private var stackTrailing: NSLayoutConstraint!
    private var dividerHeight: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)

        selectedCapsule.cornerConfiguration = .capsule()
        selectedCapsule.layer.borderWidth = 0.5
        selectedCapsule.layer.shadowColor = UIColor.black.cgColor
        selectedCapsule.layer.shadowRadius = 2
        selectedCapsule.layer.shadowOffset = CGSize(width: 0, height: 0.5)
        selectedCapsule.isUserInteractionEnabled = false
        contentView.addSubview(selectedCapsule)

        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(titleLabel)
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 5
        stack.isUserInteractionEnabled = false
        contentView.addSubview(stack)

        closeButton.addAction(UIAction { [weak self] _ in self?.onClose() }, for: .primaryActionTriggered)
        closeButton.accessibilityLabel = "关闭标签页"
        contentView.addSubview(closeButton)

        divider.backgroundColor = .separator
        divider.isUserInteractionEnabled = false
        contentView.addSubview(divider)

        for view in [selectedCapsule, stack, closeButton, divider] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        stackLeading = stack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 10)
        stackTrailing = stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -10)
        dividerHeight = divider.heightAnchor.constraint(equalToConstant: 16)
        let centerX = stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor)
        centerX.priority = .defaultHigh
        NSLayoutConstraint.activate([
            selectedCapsule.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            selectedCapsule.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            selectedCapsule.topAnchor.constraint(equalTo: contentView.topAnchor),
            selectedCapsule.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            centerX,
            stackLeading,
            stackTrailing,
            // 关闭按钮的点按区 44×44pt（审计第四节 P2），图标本身保持小号；贴在选中胶囊的左端
            closeButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            closeButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: -5),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            divider.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            divider.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1 / max(UITraitCollection.current.displayScale, 1)),
            dividerHeight,
        ])

        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(item: TabStripItem, isSelected: Bool, showsDivider: Bool, compact: Bool, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let isDark = traitCollection.userInterfaceStyle == .dark

        selectedCapsule.isHidden = !isSelected
        selectedCapsule.backgroundColor = isDark ? UIColor.white.withAlphaComponent(0.20) : UIColor.systemBackground.withAlphaComponent(0.92)
        selectedCapsule.layer.borderColor = (isDark ? UIColor.white.withAlphaComponent(0.16) : UIColor.black.withAlphaComponent(0.06)).cgColor
        selectedCapsule.layer.shadowOpacity = isDark ? 0.18 : 0.08

        let tint: UIColor = isSelected ? .label : .secondaryLabel
        iconView.image = UIImage(
            systemName: item.symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: compact ? 11 : 12, weight: .medium)
        )
        iconView.tintColor = tint
        titleLabel.text = item.title
        titleLabel.textColor = tint
        titleLabel.font = .systemFont(ofSize: compact ? 12.5 : 13.5, weight: isSelected ? .semibold : .regular)

        // 选中时给左边的关闭按钮让出位置
        stackLeading.constant = isSelected ? 32 : 10
        stackTrailing.constant = isSelected ? -32 : -10

        closeButton.isHidden = !isSelected
        // 关闭按钮只画一个小叉，不画深色实心圆（同 Safari 的标签栏；作者指出原来的叉太大，2026-12-10）。点按区仍是 44pt
        var config = UIButton.Configuration.plain()
        config.image = UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: compact ? 10 : 11, weight: .semibold)
        )
        config.baseForegroundColor = .secondaryLabel
        config.contentInsets = .zero
        closeButton.configuration = config

        divider.isHidden = !showsDivider
        dividerHeight.constant = compact ? 14 : 16

        accessibilityLabel = item.title
        accessibilityTraits = isSelected ? [.button, .selected] : [.button]
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        selectedCapsule.layer.borderColor = (traitCollection.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.16)
            : UIColor.black.withAlphaComponent(0.06)).cgColor
    }
}
