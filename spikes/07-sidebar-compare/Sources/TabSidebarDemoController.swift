// 方案三：iOS 27 UITabBarController（mode = .tabSidebar）
// 演示同一个分区侧边栏（UITab + UITabGroup）如何在 iPad 上呈现为「顶部浮动标签胶囊 ↔ 左侧可折叠侧边栏」，
// 在 iPhone 上退化为底部 Liquid Glass 标签栏，并实时暴露 iOS 27 新增的 sidebar.isAvailable 与 sidebar.preferredPlacement。

import SwiftUI
import UIKit

@MainActor
final class TabSidebarDemoController: UITabBarController, UITabBarController.Sidebar.Delegate {
    private let store: SidebarStore
    private var contentPages: [TabDemoPageController] = []
    private var availabilityChangeCount: Int = 0

    init(store: SidebarStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        mode = .tabSidebar
        sidebar.delegate = self
        sidebar.preferredLayout = .automatic
        sidebar.preferredPlacement = .automatic

        configureTabs()

        registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (self: TabSidebarDemoController, _) in
            self.refreshAllPages()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        refreshAllPages()
    }

    private func configureTabs() {
        let docsTab = makeTab(
            id: "docs",
            title: "文稿",
            symbol: "doc.text",
            summary: "顶层核心分区：在 iPad 顶部浮动胶囊与左侧侧边栏、iPhone 底部 TabBar 中均直接可见。"
        )
        let searchTab = makeTab(
            id: "search",
            title: "搜索",
            symbol: "magnifyingglass",
            summary: "全局检索分区：在 Regular 宽度可收进侧边栏或悬停在顶栏；Compact 宽度固定在底部标签栏。"
        )
        let gitTab = makeTab(
            id: "git",
            title: "Git 变更",
            symbol: "arrow.triangle.branch",
            summary: "版本管理分区：演示带角标的 UITab 在双端的一致映射。",
            badge: "3"
        )
        let outlineTab = makeTab(
            id: "outline",
            title: "大纲",
            symbol: "list.bullet.indent",
            summary: "文档结构分区：在 iPhone 底部栏占第 4 位；侧边栏在 iPhone 竖屏下不可用。"
        )

        // 二级分组：使用 UITabGroup（.rootSection）承载工作区
        let workspaceChildTabs: [UITab] = store.workspaces.map { ws in
            let tab = makeTab(
                id: "ws-\(ws.name)",
                title: ws.name,
                symbol: "folder",
                summary: "工作区「\(ws.name)」（\(ws.kind)）：挂在 UITabGroup(.rootSection) 下。iPad 展开侧边栏时直接分组直达；iPhone 竖屏无侧边栏，只能从底部「工作区」分组进入。"
            )
            tab.subtitle = ws.kind
            return tab
        }

        let workspaceGroup = UITabGroup(
            title: "工作区",
            image: UIImage(systemName: "folder.fill"),
            identifier: "group-workspaces",
            children: workspaceChildTabs
        ) { [weak self] _ in
            guard let self else { return UIViewController() }
            return self.makePageNav(
                title: "工作区",
                summary: "这是 UITabGroup 的根视图：当 iPhone 处于 Compact 宽度、侧边栏不可用时，点击底部栏「工作区」会落到这里。"
            )
        }
        workspaceGroup.sidebarAppearance = .rootSection

        tabs = [docsTab, searchTab, gitTab, outlineTab, workspaceGroup]
    }

    private func makeTab(
        id: String,
        title: String,
        symbol: String,
        summary: String,
        badge: String? = nil
    ) -> UITab {
        let tab = UITab(
            title: title,
            image: UIImage(systemName: symbol),
            identifier: id
        ) { [weak self] _ in
            guard let self else { return UIViewController() }
            return self.makePageNav(title: title, summary: summary)
        }
        tab.badgeValue = badge
        return tab
    }

    private func makePageNav(title: String, summary: String) -> UINavigationController {
        let page = TabDemoPageController(store: store, owner: self, sectionTitle: title, sectionSummary: summary)
        contentPages.append(page)
        return UINavigationController(rootViewController: page)
    }

    func updatePreferredPlacement(_ placement: UITabBarController.Sidebar.Placement) {
        sidebar.preferredPlacement = placement
        refreshAllPages()
    }

    func updatePreferredLayout(_ layout: UITabBarController.Sidebar.Layout) {
        sidebar.preferredLayout = layout
        refreshAllPages()
    }

    func toggleSidebarHidden() {
        sidebar.isHidden.toggle()
        refreshAllPages()
    }

    func refreshAllPages() {
        for page in contentPages {
            page.refresh()
        }
    }

    func buildDiagnostics(sectionTitle: String, sectionSummary: String) -> SidebarDiagnostics {
        let hText = traitCollection.horizontalSizeClass == .regular ? "Regular" : "Compact"
        let vText = traitCollection.verticalSizeClass == .regular ? "Regular" : "Compact"
        let boundsText = "\(Int(view.bounds.width))×\(Int(view.bounds.height))pt"

        let placementText: String = switch sidebar.preferredPlacement {
        case .automatic: ".automatic"
        case .sidebar: ".sidebar"
        case .tabBar: ".tabBar"
        @unknown default: "未知"
        }

        let layoutText: String = switch sidebar.preferredLayout {
        case .automatic: ".automatic"
        case .overlap: ".overlap"
        case .tile: ".tile"
        @unknown default: "未知"
        }

        let availText = sidebar.isAvailable
            ? (sidebar.isHidden ? "侧边栏可用（当前收拢为顶栏）" : "侧边栏可用（当前展开）")
            : "侧边栏不可用（系统退化为底部 TabBar）"

        return SidebarDiagnostics(
            containerTitle: "iOS 27 UITabBarController · \(sectionTitle)",
            horizontalSizeClass: hText,
            verticalSizeClass: vText,
            boundsText: boundsText,
            stateLabel: "\(availText) · placement=\(placementText) · layout=\(layoutText)",
            detailNote: "\(sectionSummary)（isAvailable 变更次数：\(availabilityChangeCount)）",
            warningText: sidebar.isAvailable ? nil : "当前窗口下 sidebar.isAvailable == false：即使将 preferredPlacement 设为 .sidebar，iPhone 竖屏仍由系统按底部 TabBar 展示。"
        )
    }

    // MARK: UITabBarController.Sidebar.Delegate

    func tabBarController(_ tabBarController: UITabBarController, sidebarAvailabilityDidChange sidebar: UITabBarController.Sidebar) {
        availabilityChangeCount += 1
        refreshAllPages()
    }

    func tabBarController(
        _ tabBarController: UITabBarController,
        sidebarVisibilityWillChange sidebar: UITabBarController.Sidebar,
        animator: any UITabBarController.Sidebar.Animating
    ) {
        animator.addCompletion { [weak self] in
            self?.refreshAllPages()
        }
    }
}

@MainActor
private final class TabDemoPageController: UIViewController {
    private let store: SidebarStore
    private weak var owner: TabSidebarDemoController?
    private let sectionTitle: String
    private let sectionSummary: String
    private var host: UIHostingController<DocumentDetailView>?
    private var lastSignature: String?

    init(store: SidebarStore, owner: TabSidebarDemoController, sectionTitle: String, sectionSummary: String) {
        self.store = store
        self.owner = owner
        self.sectionTitle = sectionTitle
        self.sectionSummary = sectionSummary
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = sectionTitle
        navigationItem.rightBarButtonItem = makeModeSwitcherBarButtonItem(store: store)

        let hosting = UIHostingController(rootView: buildRootView())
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
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    func refresh() {
        let diag = currentDiagnostics()
        let sig = "\(store.selectedPath ?? "")|\(store.mode.rawValue)|\(diag.stateLabel)|\(diag.boundsText)|\(diag.horizontalSizeClass)|\(diag.verticalSizeClass)|\(diag.detailNote)|\(owner?.sidebar.isHidden ?? true)"
        guard sig != lastSignature else { return }
        lastSignature = sig

        navigationItem.rightBarButtonItem = makeModeSwitcherBarButtonItem(store: store)
        host?.rootView = buildRootView(diag: diag)
    }

    private func currentDiagnostics() -> SidebarDiagnostics {
        owner?.buildDiagnostics(sectionTitle: sectionTitle, sectionSummary: sectionSummary)
            ?? SidebarDiagnostics(
                containerTitle: "iOS 27 标签侧边栏",
                horizontalSizeClass: "-",
                verticalSizeClass: "-",
                boundsText: "-",
                stateLabel: "初始化中",
                detailNote: sectionSummary,
                warningText: nil
            )
    }

    private func buildRootView(diag: SidebarDiagnostics? = nil) -> DocumentDetailView {
        let resolvedDiag = diag ?? currentDiagnostics()
        let controls = TabSidebarControlsView(
            isAvailable: owner?.sidebar.isAvailable ?? false,
            isHidden: owner?.sidebar.isHidden ?? true,
            placement: owner?.sidebar.preferredPlacement ?? .automatic,
            layout: owner?.sidebar.preferredLayout ?? .automatic,
            onPlacement: { [weak owner] in owner?.updatePreferredPlacement($0) },
            onLayout: { [weak owner] in owner?.updatePreferredLayout($0) },
            onToggleHidden: { [weak owner] in owner?.toggleSidebarHidden() }
        )
        return DocumentDetailView(store: store, diagnostics: resolvedDiag, extraControls: AnyView(controls))
    }
}

private struct TabSidebarControlsView: View {
    let isAvailable: Bool
    let isHidden: Bool
    let placement: UITabBarController.Sidebar.Placement
    let layout: UITabBarController.Sidebar.Layout
    let onPlacement: (UITabBarController.Sidebar.Placement) -> Void
    let onLayout: (UITabBarController.Sidebar.Layout) -> Void
    let onToggleHidden: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("iOS 27 sidebar.preferredPlacement")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    choiceButton("automatic", selected: placement == .automatic) { onPlacement(.automatic) }
                    choiceButton("sidebar", selected: placement == .sidebar) { onPlacement(.sidebar) }
                    choiceButton("tabBar", selected: placement == .tabBar) { onPlacement(.tabBar) }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("sidebar.preferredLayout（Regular 侧边栏与内容关系）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    choiceButton("automatic", selected: layout == .automatic) { onLayout(.automatic) }
                    choiceButton("overlap", selected: layout == .overlap) { onLayout(.overlap) }
                    choiceButton("tile", selected: layout == .tile) { onLayout(.tile) }
                }
            }

            if isAvailable {
                Button {
                    onToggleHidden()
                } label: {
                    Label(isHidden ? "展开左侧侧边栏" : "收起为顶部浮动胶囊", systemImage: "sidebar.left")
                        .font(.footnote.weight(.medium))
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func choiceButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.monospaced())
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(selected ? Color.accentColor : Color(.tertiarySystemFill), in: Capsule())
            .foregroundStyle(selected ? .white : .primary)
    }
}
