// 方案二：纯 SwiftUI NavigationSplitView
// 与方案一共用同一份 SharedFileTreeView 与 SidebarStore，便于直接对比 SwiftUI 与 UIKit 在 iPad / iPhone 下的折叠和旋转差异。

import SwiftUI

struct SwiftUISplitDemoView: View {
    @Bindable var store: SidebarStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    var body: some View {
        GeometryReader { proxy in
            splitContent(containerSize: proxy.size)
                .modifier(SplitStyleModifier(option: store.swiftUISplitStyle))
        }
    }

    @ViewBuilder
    private func splitContent(containerSize: CGSize) -> some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SharedFileTreeView(store: store) { path in
                store.selectDocument(path)
                // 在竖屏/紧凑态下，选中后由系统自动推入或收起；若为 prominentDetail 浮层态可顺势切至仅详情
                if horizontalSizeClass == .regular && containerSize.width <= containerSize.height {
                    columnVisibility = .detailOnly
                }
            }
            .navigationTitle("文件")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    swiftUIModeMenu
                }
            }
        } detail: {
            let diagnostics = buildDiagnostics(size: containerSize)
            DocumentDetailView(
                store: store,
                diagnostics: diagnostics,
                extraControls: AnyView(stylePickerControl)
            )
            .navigationTitle(store.selectedPath.map { store.basename(of: $0) } ?? "未选择文稿")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    swiftUIModeMenu
                }
            }
        }
    }

    private var stylePickerControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("NavigationSplitView 样式（实时对照）")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Picker("分栏样式", selection: $store.swiftUISplitStyle) {
                ForEach(SwiftUISplitStyleOption.allCases) { opt in
                    Text(opt.title).tag(opt)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var swiftUIModeMenu: some View {
        Menu {
            ForEach(PrototypeMode.allCases) { target in
                Button {
                    store.setMode(target)
                } label: {
                    if store.mode == target {
                        Label(target.title, systemImage: "checkmark")
                    } else {
                        Text(target.title)
                    }
                }
            }
        } label: {
            Label("方案", systemImage: "square.stack.3d.up")
        }
    }

    private func buildDiagnostics(size: CGSize) -> SidebarDiagnostics {
        let hText = horizontalSizeClass == .regular ? "Regular" : "Compact"
        let vText = verticalSizeClass == .regular ? "Regular" : "Compact"
        let boundsText = "\(Int(size.width))×\(Int(size.height))pt"
        let isCompact = (horizontalSizeClass != .regular)

        return SidebarDiagnostics(
            containerTitle: "SwiftUI NavigationSplitView",
            horizontalSizeClass: hText,
            verticalSizeClass: vText,
            boundsText: boundsText,
            stateLabel: isCompact
                ? "Compact · 自动折叠为单列导航栈"
                : "Regular · 样式 \(store.swiftUISplitStyle.title)",
            detailNote: isCompact
                ? "SwiftUI 在 Compact 宽度下自动将 sidebar 与 detail 折叠进单一 NavigationStack，左上角显示返回箭头回到文件树。"
                : "在 iPad 上试着切换下方分段控件：.balanced 倾向并排挤压内容区，.prominentDetail 倾向浮层覆盖保持详情完整宽度。",
            warningText: nil
        )
    }
}

private struct SplitStyleModifier: ViewModifier {
    let option: SwiftUISplitStyleOption

    func body(content: Content) -> some View {
        switch option {
        case .automatic:
            content.navigationSplitViewStyle(.automatic)
        case .balanced:
            content.navigationSplitViewStyle(.balanced)
        case .prominentDetail:
            content.navigationSplitViewStyle(.prominentDetail)
        }
    }
}
