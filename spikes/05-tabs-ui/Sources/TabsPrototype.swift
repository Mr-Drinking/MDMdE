// 标签页外壳的交互原型：只验证「标签页模型 + 两种形态」的手感，不含真实内容。【未编译验证】
//   · 宽屏（iPad）：侧边栏 + 工具栏下方的标签条，对应 iPad 上 Safari 的「单独显示标签页栏」
//   · 窄屏（iPhone）：顶部标题栏 + 底部工具栏 + 标签页总览网格，对应 iPhone 上 Safari 的「顶部」布局
// 新标签页显示起始页（文件列表）；在起始页里打开文件会替换当前标签页，与 Safari 一致。
// 正式实现里，标签条要换成 UICollectionView（拖动排序、固定、拖出成新窗口）并套用 Liquid Glass。

import SwiftUI

struct DocTab: Identifiable, Equatable {
    enum Kind: String { case start = "起始页", editor = "编辑", preview = "预览", diff = "差异" }
    let id = UUID()
    var title: String
    var kind: Kind

    var symbol: String {
        switch kind {
        case .start: return "square.grid.2x2"
        case .editor: return "doc.text"
        case .preview: return "eye"
        case .diff: return "plus.forwardslash.minus"
        }
    }
}

@Observable
final class TabStore {
    var tabs: [DocTab] = [DocTab(title: "欢迎", kind: .start)]
    var selection: DocTab.ID?

    init() { selection = tabs.first?.id }

    var current: DocTab? { tabs.first { $0.id == selection } }

    func newTab() {
        let tab = DocTab(title: "新标签页", kind: .start)
        tabs.append(tab)
        selection = tab.id
    }
    /// 在新标签页里打开（预览、差异等派生视图）
    func open(_ title: String, kind: DocTab.Kind) {
        let tab = DocTab(title: title, kind: kind)
        tabs.append(tab)
        selection = tab.id
    }
    /// 起始页里点文件：替换当前标签页的内容
    func replaceCurrent(title: String, kind: DocTab.Kind) {
        guard let index = tabs.firstIndex(where: { $0.id == selection }) else { return open(title, kind: kind) }
        let tab = DocTab(title: title, kind: kind)
        tabs[index] = tab
        selection = tab.id
    }
    func close(_ tab: DocTab) {
        guard let index = tabs.firstIndex(of: tab) else { return }
        tabs.remove(at: index)
        if tabs.isEmpty { newTab(); return }
        if selection == tab.id { selection = tabs[min(index, tabs.count - 1)].id }
    }
}

struct TabsRootView: View {
    @State private var store = TabStore()
    @State private var showsOverview = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .regular { padLayout } else { phoneLayout }
    }

    // iPad：侧边栏 + 标签条
    private var padLayout: some View {
        NavigationSplitView {
            FileList { store.replaceCurrent(title: $0, kind: .editor) }
                .navigationTitle("工作区")
        } detail: {
            VStack(spacing: 0) {
                TabStrip(store: store)
                Divider()
                TabContent(store: store)
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // iPhone：顶部标题栏 + 底部工具栏 + 总览
    private var phoneLayout: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: store.current?.symbol ?? "doc")
                Text(store.current?.title ?? "").lineLimit(1)
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(.quaternary, in: Capsule())   // 正式实现换成 Liquid Glass；点按后进入「快速打开」搜索
            .padding(.horizontal, 16)
            .padding(.vertical, 6)

            TabContent(store: store)

            HStack {
                Button("后退", systemImage: "chevron.backward") {}.disabled(true)
                Spacer()
                Button("前进", systemImage: "chevron.forward") {}.disabled(true)
                Spacer()
                Button("分享", systemImage: "square.and.arrow.up") {}
                Spacer()
                Button("新标签页", systemImage: "plus") { store.newTab() }
                Spacer()
                Button("标签页", systemImage: "square.on.square") { showsOverview = true }
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .sheet(isPresented: $showsOverview) { TabOverview(store: store) }
    }
}

struct TabStrip: View {
    let store: TabStore

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(store.tabs) { tab in
                    let selected = tab.id == store.selection
                    HStack(spacing: 6) {
                        Image(systemName: tab.symbol).font(.caption)
                        Text(tab.title).font(.subheadline).lineLimit(1)
                        Button { store.close(tab) } label: {
                            Image(systemName: "xmark").font(.caption2.weight(.bold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .frame(minWidth: 120, maxWidth: 220, minHeight: 32)
                    .background(selected ? AnyShapeStyle(.background) : AnyShapeStyle(.quaternary), in: Capsule())
                    .overlay(Capsule().strokeBorder(.separator, lineWidth: selected ? 1 : 0))
                    .contentShape(Capsule())
                    .onTapGesture { store.selection = tab.id }
                }
                Button("新标签页", systemImage: "plus") { store.newTab() }
                    .labelStyle(.iconOnly)
                    .padding(.horizontal, 8)
            }
            .padding(.horizontal, 10)
        }
        .frame(height: 44)
        .background(.bar)
    }
}

struct TabOverview: View {
    let store: TabStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(store.tabs) { tab in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(tab.kind.rawValue, systemImage: tab.symbol).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button { store.close(tab) } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                            }
                            Text(tab.title).font(.headline).lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .frame(height: 140)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.tint, lineWidth: tab.id == store.selection ? 2 : 0))
                        .onTapGesture { store.selection = tab.id; dismiss() }
                    }
                }
                .padding()
            }
            .navigationTitle("\(store.tabs.count) 个标签页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    Button("新标签页", systemImage: "plus") { store.newTab(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

struct TabContent: View {
    let store: TabStore

    var body: some View {
        Group {
            if let tab = store.current {
                switch tab.kind {
                case .start:
                    FileList { store.replaceCurrent(title: $0, kind: .editor) }
                case .editor:
                    VStack(spacing: 16) {
                        Text("编辑器：\(tab.title)").font(.title3)
                        Button("在新标签页里打开预览") { store.open("预览 · \(tab.title)", kind: .preview) }
                        Button("在新标签页里查看差异") { store.open("差异 · \(tab.title)", kind: .diff) }
                    }
                case .preview, .diff:
                    Text("\(tab.kind.rawValue)：\(tab.title)").font(.title3)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct FileList: View {
    var onOpen: (String) -> Void
    private let files = ["写作计划.md", "第一章.md", "第二章.md", "人物小传.md", "参考资料/访谈记录.md"]

    var body: some View {
        List {
            Section("最近") {
                ForEach(files.prefix(2), id: \.self) { name in Button(name) { onOpen(name) } }
            }
            Section("全部文件") {
                ForEach(files, id: \.self) { name in
                    Button { onOpen(name) } label: { Label(name, systemImage: "doc.text") }
                }
            }
        }
    }
}

@main
struct TabsSpikeApp: App {
    var body: some Scene {
        WindowGroup { TabsRootView() }
    }
}
