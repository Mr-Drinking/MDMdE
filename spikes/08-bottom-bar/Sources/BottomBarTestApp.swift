// 底栏测试：同样 5 个按钮（返回、前进、更多、预览、标签页），比较三种做法：
//   A  系统工具栏，一个 ToolbarItemGroup(placement: .bottomBar) 放 5 个按钮，宽度和分布由系统决定
//   A′ 系统工具栏，中间插 ToolbarSpacer 拆成 2 + 3 两组（宽屏顶栏现在就是两个胶囊）
//   B  自拼：HStack 等分 5 个按钮，整条用 glassEffect(.regular.interactive(), in: .capsule) 垫一块玻璃，放进 safeAreaBar(edge: .bottom)
// 每种都能放在常驻 sheet 的最低一档（正式工程现在的位置），或放在主界面底部（不用 sheet）。
// 启动参数（模拟器截图用）：-variant toolbar|toolbarSplit|glassCapsule  -placement sheet|main  -detent medium|large
//   -height 66（最低一档高度）  -dragIndicator hidden

import Observation
import SwiftUI

@main
struct BottomBarTestApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

// MARK: - 状态

enum BarVariant: String, CaseIterable, Identifiable {
    case toolbar
    case toolbarSplit
    case glassCapsule

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .toolbar: return "A"
        case .toolbarSplit: return "A′"
        case .glassCapsule: return "B"
        }
    }

    var detail: String {
        switch self {
        case .toolbar: return "A：系统工具栏，一个 ToolbarItemGroup 放 5 个按钮"
        case .toolbarSplit: return "A′：系统工具栏，ToolbarSpacer 拆成 2 + 3 两组"
        case .glassCapsule: return "B：HStack 等分 + glassEffect 胶囊，放在 safeAreaBar 里"
        }
    }
}

enum BarPlacement: String, CaseIterable, Identifiable {
    case sheet
    case main

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sheet: return "常驻 sheet 的最低一档"
        case .main: return "主界面底部（不用 sheet）"
        }
    }
}

enum BarButtonKind: String, CaseIterable, Identifiable {
    case back, forward, more, preview, tabs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .back: return "返回"
        case .forward: return "前进"
        case .more: return "更多"
        case .preview: return "预览"
        case .tabs: return "标签页"
        }
    }

    func symbol(previewing: Bool) -> String {
        switch self {
        case .back: return "chevron.backward"
        case .forward: return "chevron.forward"
        case .more: return "ellipsis"
        case .preview: return previewing ? "eye.fill" : "eye"
        case .tabs: return "square.on.square"
        }
    }
}

@Observable
final class TestState {
    var variant: BarVariant = .toolbar
    var placement: BarPlacement = .sheet
    /// 最低一档的高度，正式工程是 66pt
    var collapsedHeight: CGFloat = 66
    var detent: PresentationDetent = .height(66)
    /// B 胶囊左右离边的距离
    var capsuleInset: CGFloat = 12
    /// sheet 顶上的拖动条。最低一档只有 66pt 时它会压在按钮上沿
    var showsDragIndicator = true
    var isPreviewing = false
    var lastAction = "还没点过"
    var actionCount = 0

    var collapsedDetent: PresentationDetent { .height(collapsedHeight) }
    var isCollapsed: Bool { detent == collapsedDetent }

    func record(_ kind: BarButtonKind, _ how: String) {
        actionCount += 1
        lastAction = "\(kind.title) · \(how)（第 \(actionCount) 次）"
        if kind == .preview, how == "轻点" {
            isPreviewing.toggle()
        }
    }

    static func fromLaunchArguments() -> TestState {
        let state = TestState()
        let args = ProcessInfo.processInfo.arguments
        func value(_ key: String) -> String? {
            guard let index = args.firstIndex(of: key), index + 1 < args.count else { return nil }
            return args[index + 1]
        }
        if let raw = value("-variant"), let variant = BarVariant(rawValue: raw) { state.variant = variant }
        if let raw = value("-placement"), let placement = BarPlacement(rawValue: raw) { state.placement = placement }
        if let raw = value("-height"), let height = Double(raw) {
            state.collapsedHeight = height
            state.detent = .height(height)
        }
        if value("-dragIndicator") == "hidden" { state.showsDragIndicator = false }
        switch value("-detent") {
        case "medium": state.detent = .medium
        case "large": state.detent = .large
        default: break
        }
        return state
    }
}

// MARK: - 主界面

struct RootView: View {
    @State private var state = TestState.fromLaunchArguments()

    var body: some View {
        @Bindable var state = state
        NavigationStack {
            DocumentMock(state: state)
                .navigationTitle("底栏测试")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Picker("方案", selection: $state.variant) {
                            ForEach(BarVariant.allCases) { variant in
                                Text(variant.shortTitle).tag(variant)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 168)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        OptionsMenu(state: state)
                    }
                    if state.placement == .main {
                        BottomBarToolbarContent(state: state)
                    }
                }
                .safeAreaBar(edge: .bottom) {
                    if state.placement == .main && state.variant == .glassCapsule {
                        GlassCapsuleBar(state: state)
                    }
                }
        }
        .sheet(isPresented: Binding(
            get: { state.placement == .sheet },
            set: { _ in }
        )) {
            FileSheet(state: state)
        }
        .onChange(of: state.collapsedHeight) { _, newValue in
            state.detent = .height(newValue)
        }
    }
}

/// 右上角：放在哪、最低一档多高、B 胶囊离边多远
private struct OptionsMenu: View {
    @Bindable var state: TestState

    var body: some View {
        Menu {
            Picker("放在哪", selection: $state.placement) {
                ForEach(BarPlacement.allCases) { placement in
                    Text(placement.title).tag(placement)
                }
            }
            Menu("最低一档高度") {
                Picker("最低一档高度", selection: $state.collapsedHeight) {
                    ForEach([56, 60, 66, 72, 80] as [CGFloat], id: \.self) { height in
                        Text(height == 66 ? "66pt（正式工程）" : "\(Int(height))pt").tag(height)
                    }
                }
            }
            Toggle("显示拖动条", isOn: $state.showsDragIndicator)
            Menu("B 胶囊左右留白") {
                Picker("B 胶囊左右留白", selection: $state.capsuleInset) {
                    ForEach([0, 8, 12, 16, 24] as [CGFloat], id: \.self) { inset in
                        Text("\(Int(inset))pt").tag(inset)
                    }
                }
            }
        } label: {
            Label("选项", systemImage: "slider.horizontal.3")
        }
    }
}

// MARK: - 常驻 sheet（仿正式工程的文件面板）

private struct FileSheet: View {
    @Bindable var state: TestState

    var body: some View {
        NavigationStack {
            FileListMock(state: state)
                // 收在最低一档时只露按钮，文件列表和标题栏藏起来（正式工程也是这样）
                .opacity(state.isCollapsed ? 0 : 1)
                .navigationTitle("文件")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(state.isCollapsed ? .hidden : .visible, for: .navigationBar)
                .toolbar {
                    BottomBarToolbarContent(state: state)
                }
                .safeAreaBar(edge: .bottom) {
                    if state.variant == .glassCapsule {
                        GlassCapsuleBar(state: state)
                    }
                }
        }
        .animation(.easeInOut(duration: 0.2), value: state.isCollapsed)
        .presentationDetents([state.collapsedDetent, .medium, .large], selection: $state.detent)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(state.showsDragIndicator ? .visible : .hidden)
        .interactiveDismissDisabled()
    }
}

// MARK: - A、A′：系统工具栏

private struct BottomBarToolbarContent: ToolbarContent {
    let state: TestState

    // B 不进工具栏，由 safeAreaBar 放，这里什么也不给，免得系统留一条空工具栏
    var body: some ToolbarContent {
        if state.variant == .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                ForEach(BarButtonKind.allCases) { kind in
                    BarButton(kind: kind, state: state, fillsCell: false)
                }
            }
        } else if state.variant == .toolbarSplit {
            ToolbarItemGroup(placement: .bottomBar) {
                BarButton(kind: .back, state: state, fillsCell: false)
                BarButton(kind: .forward, state: state, fillsCell: false)
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItemGroup(placement: .bottomBar) {
                BarButton(kind: .more, state: state, fillsCell: false)
                BarButton(kind: .preview, state: state, fillsCell: false)
                BarButton(kind: .tabs, state: state, fillsCell: false)
            }
        }
    }
}

// MARK: - B：自拼玻璃胶囊

private struct GlassCapsuleBar: View {
    let state: TestState

    var body: some View {
        HStack(spacing: 0) {
            ForEach(BarButtonKind.allCases) { kind in
                BarButton(kind: kind, state: state, fillsCell: true)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 50)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal, state.capsuleInset)
        .padding(.bottom, 6)
    }
}

// MARK: - 按钮（和正式工程一样是带轻点动作的菜单：轻点执行，按住弹菜单）

private struct BarButton: View {
    let kind: BarButtonKind
    let state: TestState
    /// B 里按钮要撑满自己那一格，整格都能点
    let fillsCell: Bool

    var body: some View {
        Menu {
            Section("\(kind.title)的长按菜单") {
                Button("菜单项一", systemImage: "doc.text") { state.record(kind, "菜单项一") }
                Button("菜单项二", systemImage: "folder") { state.record(kind, "菜单项二") }
            }
        } label: {
            if fillsCell {
                Image(systemName: kind.symbol(previewing: state.isPreviewing))
                    .font(.system(size: 20, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            } else {
                Label(kind.title, systemImage: kind.symbol(previewing: state.isPreviewing))
                    .contentTransition(.symbolEffect(.replace))
            }
        } primaryAction: {
            state.record(kind, "轻点")
        }
        .tint(kind == .preview && state.isPreviewing ? .accentColor : .primary)
        .accessibilityLabel(kind.title)
    }
}

// MARK: - 假正文和假文件列表（给玻璃垫点有颜色的东西）

private struct DocumentMock: View {
    let state: TestState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(state.variant.detail)
                        .font(.headline)
                    Text("位置：\(state.placement.title)")
                    Text("上一次：\(state.lastAction)")
                        .monospacedDigit()
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(.fill.tertiary, in: .rect(cornerRadius: 14))

                ForEach(0..<14, id: \.self) { index in
                    MockSection(index: index)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }
}

private struct MockSection: View {
    let index: Int

    private static let colors: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .red]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("## 第 \(index + 1) 节")
                .font(.title3.bold())
            Text("斟酌是一个原生的 Markdown 写作编辑器。这段假正文只是为了让底栏下面有东西可以滚过去，好看出玻璃的折射和边缘的虚化效果。往上滚动，看按钮的颜色会不会跟着背景变。")
            if index.isMultiple(of: 2) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Self.colors[index % Self.colors.count].gradient)
                    .frame(height: 120)
            } else {
                Text(verbatim: "let bar = \"底栏\"\nprint(bar)")
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.fill.secondary, in: .rect(cornerRadius: 10))
            }
        }
    }
}

private struct FileListMock: View {
    let state: TestState

    var body: some View {
        List {
            Section("最近") {
                Label("README.md", systemImage: "doc.text")
                Label("路线图.md", systemImage: "doc.text")
                Label("周记 2026-12-09.md", systemImage: "doc.text")
            }
            Section("斟酌") {
                ForEach(["docs", "samples", "spikes", "Packages", "App"], id: \.self) { name in
                    Label(name, systemImage: "folder")
                }
                ForEach(0..<16, id: \.self) { index in
                    Label("笔记 \(index + 1).md", systemImage: "doc.text")
                }
            }
        }
    }
}
