// 方案一：UIKit 原生 UISplitViewController(.doubleColumn)
//   · .primary：共享文件树侧边栏（SharedFileTreeView）
//   · .secondary：宽屏详情页，系统自动提供左上角侧边栏开关按钮
//   · .compact：窄屏独立导航栈（不与 .primary 叠两层导航栏），根页即同一份文件树，点选文稿系统推入并支持左边缘侧滑返回
//   · 根据容器 bounds 宽高比与策略动态切换 preferredSplitBehavior（不读 userInterfaceIdiom / 设备方向 / UIScreen.main）

import SwiftUI
import UIKit

/// 构建跨方案统一的右上角「方案」切换菜单项（UIKit）。
@MainActor
func makeModeSwitcherBarButtonItem(store: SidebarStore) -> UIBarButtonItem {
    let actions = PrototypeMode.allCases.map { targetMode in
        UIAction(
            title: targetMode.title,
            state: store.mode == targetMode ? .on : .off
        ) { _ in
            store.setMode(targetMode)
        }
    }
    let menu = UIMenu(title: "切换原生侧边栏方案", children: actions)
    return UIBarButtonItem(title: "方案", image: UIImage(systemName: "square.stack.3d.up"), menu: menu)
}

@MainActor
final class SplitDemoContainerController: UIViewController {
    private let store: SidebarStore
    private let splitController: SplitDemoSplitViewController
    private var listenerToken: UUID?

    init(store: SidebarStore) {
        self.store = store
        self.splitController = SplitDemoSplitViewController(store: store)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let token = listenerToken {
            let store = store
            Task { @MainActor in store.removeListener(token) }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(splitController)
        splitController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(splitController.view)
        NSLayoutConstraint.activate([
            splitController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            splitController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            splitController.view.topAnchor.constraint(equalTo: view.topAnchor),
            splitController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        splitController.didMove(toParent: self)

        applyTraitOverrideIfNeeded()
        listenerToken = store.addListener { [weak self] in
            self?.applyTraitOverrideIfNeeded()
            self?.splitController.syncFromStore()
        }
    }

    private func applyTraitOverrideIfNeeded() {
        // 仅用于实验对比：打开时对子分栏控制器写入公开 traitOverrides，在 iPhone 上强行阻止折叠
        if store.forceRegularOnCompact {
            splitController.traitOverrides.horizontalSizeClass = .regular
        } else {
            splitController.traitOverrides.remove(UITraitHorizontalSizeClass.self)
        }
    }
}

@MainActor
final class SplitDemoSplitViewController: UISplitViewController, UISplitViewControllerDelegate {
    private let store: SidebarStore

    private lazy var primarySidebarVC = PrimarySidebarController(store: store) { [weak self] path in
        self?.handleSelectDocument(path, fromCompact: false)
    }
    private lazy var secondaryDetailVC = SplitDetailController(store: store, splitOwner: self, isCompactStack: false)
    private lazy var compactRootVC = CompactRootSidebarController(store: store) { [weak self] path in
        self?.handleSelectDocument(path, fromCompact: true)
    }
    private lazy var compactDetailVC = SplitDetailController(store: store, splitOwner: self, isCompactStack: true)

    private lazy var secondaryNav = UINavigationController(rootViewController: secondaryDetailVC)
    private lazy var compactNav = UINavigationController(rootViewController: compactRootVC)

    private var lastAppliedSize: CGSize = .zero
    private var lastAppliedPolicy: SplitBehaviorPolicy?

    init(store: SidebarStore) {
        self.store = store
        super.init(style: .doubleColumn)
        delegate = self
        presentsWithGesture = true
        displayModeButtonVisibility = .automatic

        let primaryNav = UINavigationController(rootViewController: primarySidebarVC)
        setViewController(primaryNav, for: .primary)
        setViewController(secondaryNav, for: .secondary)
        setViewController(compactNav, for: .compact)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        compactNav.navigationBar.prefersLargeTitles = true
        registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (self: SplitDemoSplitViewController, _) in
            self.applyBehaviorPolicy(size: self.view.bounds.size, force: true)
            self.refreshDiagnostics()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        presentsWithGesture = !isCollapsed
        applyBehaviorPolicy(size: view.bounds.size, force: false)
        refreshDiagnostics()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate { _ in
            self.applyBehaviorPolicy(size: size, force: true)
        } completion: { _ in
            self.refreshDiagnostics()
        }
    }

    func syncFromStore() {
        applyBehaviorPolicy(size: view.bounds.size, force: true)
        if isCollapsed {
            if store.selectedPath != nil && compactNav.topViewController !== compactDetailVC {
                compactNav.pushViewController(compactDetailVC, animated: false)
            }
        }
        primarySidebarVC.refreshMenu()
        compactRootVC.refreshMenu()
        secondaryDetailVC.refreshAll()
        compactDetailVC.refreshAll()
    }

    private func handleSelectDocument(_ path: String, fromCompact: Bool) {
        store.selectDocument(path)
        if fromCompact || isCollapsed {
            if compactNav.topViewController !== compactDetailVC {
                compactNav.pushViewController(compactDetailVC, animated: true)
            }
        } else {
            // 竖屏浮层（.overlay）下选中新文稿后自动收起侧边栏，同 Safari / MDMdE
            if displayMode == .oneOverSecondary || splitBehavior == .overlay {
                hide(.primary)
            }
        }
        refreshDiagnostics()
    }

    private func applyBehaviorPolicy(size: CGSize, force: Bool) {
        guard size.width > 0 && size.height > 0 else { return }
        guard force || lastAppliedSize != size || lastAppliedPolicy != store.splitPolicy else { return }
        lastAppliedSize = size
        lastAppliedPolicy = store.splitPolicy

        guard traitCollection.horizontalSizeClass == .regular else { return }

        let isWide = size.width > size.height
        switch store.splitPolicy {
        case .adaptive:
            if isWide {
                preferredSplitBehavior = .tile
                preferredDisplayMode = .oneBesideSecondary
            } else {
                preferredSplitBehavior = .overlay
                preferredDisplayMode = store.selectedPath == nil ? .oneOverSecondary : .secondaryOnly
            }
        case .systemAuto:
            preferredSplitBehavior = .automatic
            preferredDisplayMode = .automatic
        case .forceTile:
            preferredSplitBehavior = .tile
            preferredDisplayMode = .oneBesideSecondary
        case .forceOverlay:
            preferredSplitBehavior = .overlay
            preferredDisplayMode = .oneOverSecondary
        case .forceDisplace:
            preferredSplitBehavior = .displace
            preferredDisplayMode = .oneBesideSecondary
        }
    }

    func refreshDiagnostics() {
        secondaryDetailVC.refreshAll()
        compactDetailVC.refreshAll()
    }

    func buildDiagnostics(forCompactStack: Bool) -> SidebarDiagnostics {
        let hText = traitCollection.horizontalSizeClass == .regular ? "Regular" : "Compact"
        let vText = traitCollection.verticalSizeClass == .regular ? "Regular" : "Compact"
        let boundsText = "\(Int(view.bounds.width))×\(Int(view.bounds.height))pt"

        let behaviorName: String = switch splitBehavior {
        case .automatic: ".automatic"
        case .tile: ".tile（并排挤压）"
        case .overlay: ".overlay（浮层覆盖）"
        case .displace: ".displace（整页右移）"
        @unknown default: "未知"
        }

        let displayName: String = switch displayMode {
        case .secondaryOnly: "仅内容区（侧边栏收起）"
        case .oneBesideSecondary: "侧边栏与内容区并排"
        case .oneOverSecondary: "侧边栏浮层盖在内容上"
        default: "多栏显示"
        }

        if isCollapsed || forCompactStack {
            return SidebarDiagnostics(
                containerTitle: "UIKit UISplitViewController（折叠态）",
                horizontalSizeClass: hText,
                verticalSizeClass: vText,
                boundsText: boundsText,
                stateLabel: "isCollapsed = true · 单列推入导航栈",
                detailNote: "窄屏（iPhone 或 iPad 窄分屏）下分栏自动折叠，同一份文件树退化为导航栈根页，点文稿水平推入此页，支持左边缘右滑返回。",
                warningText: nil
            )
        }

        let warning: String? = store.forceRegularOnCompact && view.bounds.width < 520
            ? "已开启「强行 Regular 不折叠」实验：当前宽度仅 \(Int(view.bounds.width))pt，点左上角展开侧边栏可见其几乎遮满整屏——这就是 MDMdE 在 iPhone 上放弃盖层侧边栏的原因。"
            : nil

        return SidebarDiagnostics(
            containerTitle: "UIKit UISplitViewController（展开态）",
            horizontalSizeClass: hText,
            verticalSizeClass: vText,
            boundsText: boundsText,
            stateLabel: "\(behaviorName) · \(displayName)",
            detailNote: splitBehavior == .overlay
                ? "当前为浮层覆盖：展开侧边栏时下方正文行宽保持不变，点选文稿或遮罩自动收回。"
                : "当前为并排布局：展开或收起左侧栏时，下方正文的排版行宽会实时自适应重排。",
            warningText: warning
        )
    }

    // MARK: UISplitViewControllerDelegate

    func splitViewController(_ svc: UISplitViewController, willChangeTo displayMode: UISplitViewController.DisplayMode) {
        DispatchQueue.main.async { [weak self] in
            self?.refreshDiagnostics()
        }
    }

    func splitViewControllerDidCollapse(_ svc: UISplitViewController) {
        if store.selectedPath != nil && compactNav.topViewController !== compactDetailVC {
            compactNav.setViewControllers([compactRootVC, compactDetailVC], animated: false)
        }
        refreshDiagnostics()
    }

    func splitViewControllerDidExpand(_ svc: UISplitViewController) {
        applyBehaviorPolicy(size: view.bounds.size, force: true)
        refreshDiagnostics()
    }
}

// MARK: - 宽屏 Primary 侧边栏控制器 & 窄屏 Compact 根列表控制器（复用同一份 SharedFileTreeView）

@MainActor
private final class PrimarySidebarController: UIViewController {
    private let store: SidebarStore
    private let onSelect: (String) -> Void

    init(store: SidebarStore, onSelect: @escaping (String) -> Void) {
        self.store = store
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "文件（侧边栏）"
        navigationItem.largeTitleDisplayMode = .never
        embedSwiftUI(SharedFileTreeView(store: store, onSelectDocument: onSelect))
        refreshMenu()
    }

    func refreshMenu() {
        navigationItem.rightBarButtonItem = makeModeSwitcherBarButtonItem(store: store)
    }
}

@MainActor
private final class CompactRootSidebarController: UIViewController {
    private let store: SidebarStore
    private let onSelect: (String) -> Void

    init(store: SidebarStore, onSelect: @escaping (String) -> Void) {
        self.store = store
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "文件"
        navigationItem.largeTitleDisplayMode = .always
        embedSwiftUI(SharedFileTreeView(store: store, onSelectDocument: onSelect))
        refreshMenu()
    }

    func refreshMenu() {
        navigationItem.rightBarButtonItems = [
            makeModeSwitcherBarButtonItem(store: store),
            makePolicyMenuItem(store: store),
        ]
    }
}

@MainActor
private final class SplitDetailController: UIViewController {
    private let store: SidebarStore
    private weak var splitOwner: SplitDemoSplitViewController?
    private let isCompactStack: Bool
    private var host: UIHostingController<DocumentDetailView>?
    private var lastSignature: String?

    init(store: SidebarStore, splitOwner: SplitDemoSplitViewController, isCompactStack: Bool) {
        self.store = store
        self.splitOwner = splitOwner
        self.isCompactStack = isCompactStack
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        let initial = DocumentDetailView(store: store, diagnostics: currentDiagnostics())
        let hosting = UIHostingController(rootView: initial)
        self.host = hosting
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hosting.didMove(toParent: self)
        refreshAll()
    }

    func refreshAll() {
        let diag = currentDiagnostics()
        let sig = "\(store.selectedPath ?? "")|\(store.mode.rawValue)|\(store.splitPolicy.rawValue)|\(store.forceRegularOnCompact)|\(diag.stateLabel)|\(diag.boundsText)|\(diag.horizontalSizeClass)|\(diag.verticalSizeClass)|\(diag.warningText ?? "")"
        guard sig != lastSignature else { return }
        lastSignature = sig

        title = store.selectedPath.map { store.basename(of: $0) } ?? "未选择文稿"
        navigationItem.rightBarButtonItems = [
            makeModeSwitcherBarButtonItem(store: store),
            makePolicyMenuItem(store: store),
        ]
        host?.rootView = DocumentDetailView(store: store, diagnostics: diag)
    }

    private func currentDiagnostics() -> SidebarDiagnostics {
        if let splitOwner {
            return splitOwner.buildDiagnostics(forCompactStack: isCompactStack)
        }
        return SidebarDiagnostics(
            containerTitle: "UIKit 分栏",
            horizontalSizeClass: "-",
            verticalSizeClass: "-",
            boundsText: "-",
            stateLabel: "初始化中",
            detailNote: "",
            warningText: nil
        )
    }
}

@MainActor
private func makePolicyMenuItem(store: SidebarStore) -> UIBarButtonItem {
    let policyActions = SplitBehaviorPolicy.allCases.map { policy in
        UIAction(title: policy.title, state: store.splitPolicy == policy ? .on : .off) { _ in
            store.setSplitPolicy(policy)
        }
    }
    let policyMenu = UIMenu(title: "iPad 分栏策略", options: .displayInline, children: policyActions)

    let expAction = UIAction(
        title: "实验：强行 Regular 不折叠（iPhone 对比）",
        image: UIImage(systemName: "exclamationmark.triangle"),
        state: store.forceRegularOnCompact ? .on : .off
    ) { _ in
        store.setForceRegular(!store.forceRegularOnCompact)
    }
    let expMenu = UIMenu(title: "折叠对比实验", options: .displayInline, children: [expAction])

    let rootMenu = UIMenu(title: "分栏行为设置", children: [policyMenu, expMenu])
    return UIBarButtonItem(title: "行为", image: UIImage(systemName: "slider.horizontal.3"), menu: rootMenu)
}

extension UIViewController {
    @MainActor
    func embedSwiftUI<Content: View>(_ content: Content) {
        let host = UIHostingController(rootView: content)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
    }
}
