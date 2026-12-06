// 标签页外壳的交互原型，照 2026-12-06 定的主界面（docs/safari-tabs.md）。不含真实的编辑器和预览。
//   · iPhone 竖屏：没有打开的文稿时只有文件树，照备忘录；打开文稿后进入标签页，照 Safari 的「顶部」布局。
//     两种状态共用一个导航栈：点开第一篇时文稿推进来，关掉最后一个标签页时退回文件树，动画都是系统导航自带的
//   · iPhone 横屏：照 Safari 横屏，按钮都在顶部一行，下面一行标签条，文件树整页弹出
//   · iPad：侧边栏文件树 + 工具栏 + 工具栏下的标签条
// 文件树只有一页，文件夹同「文件」App 那样就地展开，展开状态记住。
// 正式实现里，标签条和总览要换成集合视图（拖动排序、固定、拖出成新窗口）。

import SwiftUI

@main
struct TabsSpikeApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isLandscape = true
    /// 实验：iPhone 上也用盖在内容上的侧边栏。开关在设置里，默认关。
    @AppStorage("phoneOverlaySidebar") private var phoneOverlaySidebar = false

    var body: some View {
        @Bindable var model = model
        Group {
            if sizeClass == .regular {
                splitView
                // 照 Safari：iPad 横屏时侧边栏常开，和内容并排；竖屏时收起，打开时盖在内容上，内容不缩窄。
                // 没有打开的文稿时总是露出文件树；竖屏时在侧边栏里打开文稿，侧边栏随之收回。
                .onGeometryChange(for: Bool.self) { proxy in
                    proxy.size.width > proxy.size.height
                } action: { landscape in
                    isLandscape = landscape
                    columnVisibility = landscape || model.tabs.isEmpty ? .all : .detailOnly
                }
                .onChange(of: model.currentDocument) { _, document in
                    if document != nil && !isLandscape { columnVisibility = .detailOnly }
                }
                .onChange(of: model.tabs.isEmpty) { _, empty in
                    if empty { columnVisibility = .all }
                }
            } else if phoneOverlaySidebar {
                phoneSplitView
            } else {
                // 只有文件树和标签页不分成两个视图：换整个根视图系统不当作导航，不会配动画。
                TabContainer()
            }
        }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .files: FilesSheet()
            case .settings: SettingsSheet()
            case .outline: OutlineSheet()
            }
        }
        .fullScreenCover(isPresented: $model.showsOverview) {
            TabOverview()
        }
    }

    /// iPad 的分栏，横竖屏用两种样式，同 Safari：横屏并排（balanced），竖屏盖在内容上（prominentDetail）。
    /// 分栏样式不能随方向改，只能换成另一个分栏视图；标签页、导航栈都在 AppModel 里，换掉不会丢。
    /// 正式实现可以用 UISplitViewController，按方向改 preferredSplitBehavior，不用重建（未验证）。
    @ViewBuilder
    private var splitView: some View {
        let split = NavigationSplitView(columnVisibility: $columnVisibility) {
            Sidebar()
        } detail: {
            detail
        }
        if isLandscape {
            split.navigationSplitViewStyle(.balanced)
        } else {
            split.navigationSplitViewStyle(.prominentDetail)
        }
    }

    /// 实验：在 iPhone 上强行用盖上来的侧边栏。分栏视图在窄尺寸上会折叠成导航栈；
    /// 这里把它的水平尺寸类改成 regular 骗过去。两栏里面的尺寸类由分栏视图重新给，是 regular，
    /// 在里面改回 compact 不管用，栏要靠 forcesPhoneChrome 标记照 iPhone 的样子排。
    private var phoneSplitView: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            Sidebar()
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.prominentDetail)
        .environment(\.forcesPhoneChrome, true)
        .environment(\.horizontalSizeClass, .regular)
        .onAppear { columnVisibility = model.tabs.isEmpty ? .all : .detailOnly }
        .onChange(of: model.currentDocument) { _, document in
            if document != nil { columnVisibility = .detailOnly }
        }
        .onChange(of: model.tabs.isEmpty) { _, empty in
            if empty { columnVisibility = .all }
        }
    }

    /// iPad 上从侧边栏点开文稿是直接换掉内容区，这是系统分栏视图本来的样子，不另加动画。
    @ViewBuilder
    private var detail: some View {
        if model.tabs.isEmpty {
            EmptyDetail()
        } else {
            TabContainer()
        }
    }
}

/// 当前标签页的导航栈：首页（文件树）之下只有文稿一层。切换标签页时整个换掉（.id），各标签页互不影响。
/// iPhone 上没有标签页时也是它：首页照备忘录的栏，点开第一篇时同一个导航栈把文稿推进来。
struct TabContainer: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.currentStack) {
            HomePage()
                .environment(\.chromeStyle, model.homeChromeStyle)
                .navigationDestination(for: Route.self) { route in
                    DocumentPage(path: route.path)
                }
        }
        .id(model.stackKey)
    }
}

/// iPad 上没有打开的文稿时的内容区：上面列最近打开，点一下就开；下面是系统空状态视图的提示和「新建文稿」。
/// 还没有打开过文稿时只有提示。
struct EmptyDetail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.recent.isEmpty {
            prompt
        } else {
            List {
                Section("最近打开") {
                    ForEach(model.recent, id: \.self) { path in
                        DocumentRow(path: path) { model.open(path) }
                    }
                }
                Section {
                    prompt
                }
                .listRowBackground(Color.clear)
            }
        }
    }

    private var prompt: some View {
        ContentUnavailableView {
            Label("没有打开的文稿", systemImage: "doc.text")
        } description: {
            Text("在左边的文件树里点一篇文稿，或者新建一篇。")
        } actions: {
            Button("新建文稿") { model.createDocument(in: model.currentFolder) }
        }
    }
}

/// iPad 的侧边栏：文件树，和首页同一套行、同一份展开状态。不放大纲，大纲在「≡」菜单里。
struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            // 整节可以收起，用系统列表自带的可收起分节；收起状态和首页的文件树共用。
            ForEach(model.workspaces) { workspace in
                Section(workspace.name, isExpanded: Binding(
                    get: { model.isWorkspaceExpanded(workspace.name) },
                    set: { model.setWorkspaceExpanded(workspace.name, $0) }
                )) {
                    TreeRows(paths: model.children(of: workspace.name))
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("文件")
        .toolbar {
            // 待定：侧边栏里新建和设置放在哪。
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("新建文件夹", systemImage: "folder.badge.plus") { model.createFolder(in: model.currentFolder) }
                Button("新建文稿", systemImage: "square.and.pencil") { model.createDocument(in: model.currentFolder) }
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) {
                SettingsButton()
            }
        }
    }
}
