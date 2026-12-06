// App 入口：通过根容器在三种原生侧边栏方案之间无损切换，共享同一份 SidebarStore。

import SwiftUI
import UIKit

@main
struct SidebarCompareApp: App {
    @State private var store: SidebarStore = {
        let s = SidebarStore()
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-mode"), idx + 1 < args.count,
           let m = PrototypeMode(rawValue: args[idx + 1]) {
            s.mode = m
        }
        return s
    }()

    var body: some Scene {
        WindowGroup {
            RootPrototypeHost(store: store)
                .ignoresSafeArea()
        }
    }
}

private struct RootPrototypeHost: UIViewControllerRepresentable {
    let store: SidebarStore

    func makeUIViewController(context: Context) -> RootSwitcherViewController {
        RootSwitcherViewController(store: store)
    }

    func updateUIViewController(_ uiViewController: RootSwitcherViewController, context: Context) {}
}

@MainActor
final class RootSwitcherViewController: UIViewController {
    private let store: SidebarStore
    private var listenerToken: UUID?
    private var currentMode: PrototypeMode?
    private var currentChild: UIViewController?

    init(store: SidebarStore) {
        self.store = store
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
        installModeIfNeeded()
        listenerToken = store.addListener { [weak self] in
            self?.installModeIfNeeded()
        }
    }

    private func installModeIfNeeded() {
        guard currentMode != store.mode else { return }
        currentMode = store.mode

        if let old = currentChild {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }

        let next: UIViewController
        switch store.mode {
        case .uikitSplit:
            next = SplitDemoContainerController(store: store)
        case .swiftUISplit:
            next = UIHostingController(rootView: SwiftUISplitDemoView(store: store))
        case .tabSidebar:
            next = TabSidebarDemoController(store: store)
        }

        addChild(next)
        next.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(next.view)
        NSLayoutConstraint.activate([
            next.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            next.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            next.view.topAnchor.constraint(equalTo: view.topAnchor),
            next.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        next.didMove(toParent: self)
        currentChild = next
    }
}
