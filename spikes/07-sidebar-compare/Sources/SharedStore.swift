// 共享数据模型与复用视图：三种原生侧边栏方案共用同一份工作区、展开状态与当前选中文档。

import Observation
import SwiftUI

/// 顶部方案切换枚举。
enum PrototypeMode: String, CaseIterable, Identifiable {
    case uikitSplit = "uikitSplit"
    case swiftUISplit = "swiftUISplit"
    case tabSidebar = "tabSidebar"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .uikitSplit: return "1. UIKit 分栏（MDMdE 文件树）"
        case .swiftUISplit: return "2. SwiftUI NavigationSplitView"
        case .tabSidebar: return "3. iOS 27 标签侧边栏 UITabBarController"
        }
    }

    var shortTitle: String {
        switch self {
        case .uikitSplit: return "UIKit 分栏"
        case .swiftUISplit: return "SwiftUI 分栏"
        case .tabSidebar: return "iOS 27 标签侧栏"
        }
    }
}

/// UIKit 分栏策略切换（便于真机对照各种原生行为）。
enum SplitBehaviorPolicy: String, CaseIterable, Identifiable {
    case adaptive = "adaptive"
    case systemAuto = "systemAuto"
    case forceTile = "forceTile"
    case forceOverlay = "forceOverlay"
    case forceDisplace = "forceDisplace"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .adaptive: return "自适应（横屏并排 / 竖屏浮层）"
        case .systemAuto: return "系统默认（.automatic）"
        case .forceTile: return "强制并排（.tile）"
        case .forceOverlay: return "强制浮层（.overlay）"
        case .forceDisplace: return "强制推开（.displace）"
        }
    }
}

/// SwiftUI NavigationSplitView 样式对照。
enum SwiftUISplitStyleOption: String, CaseIterable, Identifiable {
    case automatic = "automatic"
    case balanced = "balanced"
    case prominentDetail = "prominentDetail"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return ".automatic"
        case .balanced: return ".balanced"
        case .prominentDetail: return ".prominentDetail"
        }
    }
}

struct WorkspaceItem: Identifiable, Hashable {
    let name: String
    let kind: String
    var id: String { name }
}

/// 跨方案共享的侧边栏状态：展开的工作区、展开的文件夹、选中的文稿路径。
@Observable
@MainActor
final class SidebarStore {
    var mode: PrototypeMode = .uikitSplit
    var splitPolicy: SplitBehaviorPolicy = .adaptive
    var swiftUISplitStyle: SwiftUISplitStyleOption = .automatic

    /// 实验开关：通过公开的 traitOverrides.horizontalSizeClass = .regular 强制不折叠，
    /// 便于在 iPhone 上直观看到强行弹浮层侧边栏的效果与代价。
    var forceRegularOnCompact: Bool = false

    let workspaces: [WorkspaceItem] = [
        WorkspaceItem(name: "我的小说", kind: "本机"),
        WorkspaceItem(name: "MDMdE", kind: "Git"),
        WorkspaceItem(name: "随笔", kind: "iCloud"),
    ]

    let files: [String: String] = [
        "我的小说/README.md": """
        # 我的小说

        长篇写作工作区。正文放在根目录，设定与素材放在「资料」文件夹里。

        试着在 iPad 横屏、iPad 竖屏、iPad 窄分屏与 iPhone 上分别展开/收起左侧栏，观察本段长文字的行宽是否会随侧边栏开合而重新折行：
        - `.tile` 并排模式下，侧边栏展开会挤压内容区，正文宽度实时重排。
        - `.overlay` 浮层模式下，侧边栏盖在内容上方并压暗背景，正文行宽纹丝不动。
        - `Compact`（iPhone 或 iPad 窄分屏）下，分栏自动折叠成单列导航栈，侧边栏变成根列表，点文稿水平推入此页。
        """,
        "我的小说/写作计划.md": """
        # 写作计划

        ## 进度

        - [x] 人物小传
        - [ ] 第一章初稿
        - [ ] 第二章初稿

        ## 备忘

        每章控制在 **一万字** 以内。切到右上角「方案」菜单，可以无缝把同一份侧边栏数据切到 SwiftUI NavigationSplitView 或 iOS 27 UITabBarController 对比体验。
        """,
        "我的小说/第一章.md": """
        # 第一章　初到北平

        民国二十四年的秋天，沈先生第一次走进胡同口的茶馆。

        茶馆里坐满了人，说书先生刚刚开场。天黑以后，他沿着前门大街往南走，路灯把石板路照得发亮。

        这段正文专门留出多行中文段落，用来检验不同侧边栏模式下的视觉稳定性：
        1. iPad 横屏展开/收起侧边栏时，行宽是否流畅过渡；
        2. iPad 竖屏滑出侧边栏时，正文是否完全不跳动；
        3. iPhone 竖屏从左边缘右滑返回时，导航转场是否跟手。
        """,
        "我的小说/资料/人物小传.md": """
        # 人物小传

        ## 沈先生
        三十出头，留过洋，说话慢。

        ## 王掌柜
        茶馆掌柜，记性好，认得胡同里每一户人家。
        """,
        "我的小说/资料/地图/北平.md": """
        # 北平地图笔记

        - 前门大街
        - 大栅栏
        - 琉璃厂

        深层嵌套目录用来验证就地展开（DisclosureGroup）在宽屏侧边栏与窄屏根列表中的一致性。
        """,
        "MDMdE/README.md": """
        # MDMdE（斟酌）

        iOS / iPadOS 27.2 原生 Markdown 写作编辑器。

        布局只看 horizontalSizeClass 与容器实际宽高，不按 userInterfaceIdiom 或屏幕方向硬编码。
        """,
        "MDMdE/docs/scope.md": """
        # 范围与跨端侧边栏

        - 宽屏（Regular）：使用分栏视图，横屏并排，竖屏浮层覆盖并在选中后自动收回。
        - 窄屏（Compact）：不盖浮层侧边栏，折叠为完整一页的文件树根列表，点击文稿系统推入。
        - iPhone 强行盖层方案已在实验 05 中否决，本 App 在方案一菜单里保留了公开 API 开关供真机直观看差异。
        """,
        "MDMdE/docs/decisions.md": """
        # 技术决策摘录（ADR-006 / ADR-008）

        - 最低系统：iOS / iPadOS 27.2。
        - 侧边栏与文件树共享同一份展开/收起状态。
        - `UITabBarController.Sidebar` 适合 App 分区导航，在 Compact 宽度下系统自动切回底部 TabBar，不在 iPhone 竖屏提供常驻侧边栏。
        """,
        "随笔/2026-12-01.md": """
        # 十二月一日

        下雪了。打开 iPhone 和 iPad 模拟器并排运行，对比同一份侧边栏在不同尺寸类下的表现。
        """,
        "随笔/读书笔记.md": """
        # 读书笔记

        ## 《城南旧事》

        冬阳，童年，骆驼队。
        """,
    ]

    var expandedWorkspaces: Set<String> = ["我的小说", "MDMdE", "随笔"]
    var expandedFolders: Set<String> = ["我的小说/资料", "MDMdE/docs"]
    var selectedPath: String? = "我的小说/第一章.md"

    /// 供 UIKit 容器监听变更的回调列表。
    private var listeners: [UUID: @MainActor () -> Void] = [:]

    func addListener(_ block: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        listeners[token] = block
        return token
    }

    func removeListener(_ token: UUID) {
        listeners.removeValue(forKey: token)
    }

    func notifyChange() {
        for block in listeners.values {
            block()
        }
    }

    func selectDocument(_ path: String) {
        selectedPath = path
        revealAncestors(of: path)
        notifyChange()
    }

    func clearSelection() {
        selectedPath = nil
        notifyChange()
    }

    func setMode(_ newMode: PrototypeMode) {
        guard mode != newMode else { return }
        mode = newMode
        notifyChange()
    }

    func setSplitPolicy(_ policy: SplitBehaviorPolicy) {
        guard splitPolicy != policy else { return }
        splitPolicy = policy
        notifyChange()
    }

    func setForceRegular(_ enabled: Bool) {
        guard forceRegularOnCompact != enabled else { return }
        forceRegularOnCompact = enabled
        notifyChange()
    }

    func children(of folderPath: String) -> [(path: String, isFolder: Bool)] {
        let prefix = folderPath + "/"
        var folders = Set<String>()
        var docs: [String] = []
        for path in files.keys where path.hasPrefix(prefix) {
            let rest = path.dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") {
                folders.insert(prefix + String(rest[..<slash]))
            } else {
                docs.append(path)
            }
        }
        let folderItems = folders.sorted().map { (path: $0, isFolder: true) }
        let docItems = docs.sorted().map { (path: $0, isFolder: false) }
        return folderItems + docItems
    }

    func basename(of path: String) -> String {
        if let idx = path.lastIndex(of: "/") {
            return String(path[path.index(after: idx)...])
        }
        return path
    }

    func dirname(of path: String) -> String {
        if let idx = path.lastIndex(of: "/") {
            return String(path[..<idx])
        }
        return ""
    }

    func revealAncestors(of path: String) {
        let parts = path.split(separator: "/").map(String.init)
        guard let ws = parts.first else { return }
        expandedWorkspaces.insert(ws)
        if parts.count > 2 {
            for end in 2..<parts.count {
                expandedFolders.insert(parts[0..<end].joined(separator: "/"))
            }
        }
    }
}

// MARK: - 复用的 SwiftUI 文件树（iPad 侧边栏与 iPhone 根列表共用）

struct SharedFileTreeView: View {
    @Bindable var store: SidebarStore
    let onSelectDocument: (String) -> Void

    var body: some View {
        List {
            ForEach(store.workspaces) { ws in
                Section(isExpanded: Binding(
                    get: { store.expandedWorkspaces.contains(ws.name) },
                    set: { expanded in
                        if expanded { store.expandedWorkspaces.insert(ws.name) }
                        else { store.expandedWorkspaces.remove(ws.name) }
                    }
                )) {
                    TreeNodeRows(
                        store: store,
                        items: store.children(of: ws.name),
                        onSelectDocument: onSelectDocument
                    )
                } header: {
                    HStack {
                        Text(ws.name)
                        Spacer()
                        Text(ws.kind)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }
}

private struct TreeNodeRows: View {
    @Bindable var store: SidebarStore
    let items: [(path: String, isFolder: Bool)]
    let onSelectDocument: (String) -> Void

    var body: some View {
        ForEach(items, id: \.path) { item in
            if item.isFolder {
                DisclosureGroup(isExpanded: Binding(
                    get: { store.expandedFolders.contains(item.path) },
                    set: { expanded in
                        if expanded { store.expandedFolders.insert(item.path) }
                        else { store.expandedFolders.remove(item.path) }
                    }
                )) {
                    TreeNodeRows(
                        store: store,
                        items: store.children(of: item.path),
                        onSelectDocument: onSelectDocument
                    )
                } label: {
                    Label {
                        HStack {
                            Text(store.basename(of: item.path))
                            Spacer()
                            Text("\(store.children(of: item.path).count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "folder")
                            .foregroundStyle(.tint)
                    }
                }
            } else {
                let isSelected = store.selectedPath == item.path
                Button {
                    onSelectDocument(item.path)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text")
                            .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        Text(store.basename(of: item.path))
                            .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                            .fontWeight(isSelected ? .semibold : .regular)
                            .lineLimit(1)
                        Spacer()
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tint)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - 实时尺寸类与侧边栏状态诊断卡 + 文档正文视图

struct SidebarDiagnostics: Equatable {
    let containerTitle: String
    let horizontalSizeClass: String
    let verticalSizeClass: String
    let boundsText: String
    let stateLabel: String
    let detailNote: String
    let warningText: String?
}

struct DocumentDetailView: View {
    @Bindable var store: SidebarStore
    let diagnostics: SidebarDiagnostics
    let extraControls: AnyView?

    init(store: SidebarStore, diagnostics: SidebarDiagnostics, extraControls: AnyView? = nil) {
        self.store = store
        self.diagnostics = diagnostics
        self.extraControls = extraControls
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 实时端侧诊断卡
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "sidebar.left")
                            .foregroundStyle(.tint)
                        Text(diagnostics.containerTitle)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(diagnostics.horizontalSizeClass)
                            .font(.caption.monospaced().weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.tint.opacity(0.14), in: Capsule())
                            .foregroundStyle(.tint)
                    }

                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                        GridRow {
                            Text("当前形态").foregroundStyle(.secondary)
                            Text(diagnostics.stateLabel).fontWeight(.medium)
                        }
                        GridRow {
                            Text("尺寸类 / 宽高").foregroundStyle(.secondary)
                            Text("H:\(diagnostics.horizontalSizeClass) · V:\(diagnostics.verticalSizeClass) · \(diagnostics.boundsText)")
                                .font(.caption.monospaced())
                        }
                    }
                    .font(.caption)

                    Text(diagnostics.detailNote)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if let warning = diagnostics.warningText {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(warning)
                                .font(.footnote)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if let extraControls {
                        Divider()
                        extraControls
                    }
                }
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                // 选中文档正文（用于观察侧边栏开合时行宽是否重排）
                if let path = store.selectedPath, let content = store.files[path] {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.text")
                                .foregroundStyle(.secondary)
                            Text(path)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Divider()
                        Text(content)
                            .font(.body)
                            .lineSpacing(6)
                            .textSelection(.enabled)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    ContentUnavailableView(
                        "未选择文稿",
                        systemImage: "doc.text.magnifyingglass",
                        description: Text("请从左侧文件树或根列表中点选一篇 Markdown 文稿。")
                    )
                    .padding(.vertical, 32)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
    }
}
