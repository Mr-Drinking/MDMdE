// 栏上的东西：
//   · iPhone 竖屏、标签页里：照 Safari 的「顶部」布局，顶部地址栏、底部一整条工具栏
//   · iPhone 横屏、iPad：照 Safari 横屏和 iPad，按钮都在顶部一行，下面一行标签条
//   · iPhone 只有文件树时：照备忘录
// 能用系统控件的都用系统控件（CLAUDE.md 第 13 条）：导航栏、工具栏、带主操作的菜单、底栏搜索框、UITextField。
// 自绘的只有标签条，以及地址栏的玻璃胶囊。

import SwiftUI
import UIKit

/// 页面外面套哪一种栏：标签页里照 Safari，只有文件树时照备忘录。由外层的容器设定。
enum ChromeStyle {
    case safari, notes
}

extension EnvironmentValues {
    @Entry var chromeStyle: ChromeStyle = .safari
    /// 实验：iPhone 上强行用盖上来的侧边栏时，分栏视图里面的尺寸类是 regular，靠这个标记让栏仍照 iPhone 的样子排。
    @Entry var forcesPhoneChrome = false
}

enum PageKind: Equatable {
    case home
    case document(String)

    var documentPath: String? {
        if case .document(let path) = self { return path }
        return nil
    }
}

extension View {
    func pageChrome(_ kind: PageKind, showsFind: Binding<Bool> = .constant(false)) -> some View {
        modifier(PageChrome(kind: kind, showsFind: showsFind))
    }
}

struct PageChrome: ViewModifier {
    let kind: PageKind
    @Binding var showsFind: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.chromeStyle) private var chromeStyle
    @Environment(\.forcesPhoneChrome) private var forcesPhoneChrome

    @ViewBuilder
    func body(content: Content) -> some View {
        if chromeStyle == .notes && kind == .home {
            // 只有文件树（没有打开的文稿）：照备忘录。文稿页总是 Safari 的栏，不管外面设的是什么。
            content
                .navigationBarTitleDisplayMode(.large)
                .modifier(NotesChrome())
        } else if (sizeClass == .regular && !forcesPhoneChrome) || verticalSizeClass == .compact {
            // iPad，以及 iPhone 横屏：照 Safari 横屏，按钮都在顶部一行，标签条在下面一行。
            content
                .overlay { addressResults }
                .navigationBarBackButtonHidden(true)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { wideToolbar }
                .safeAreaBar(edge: .top) { TabStrip() }
        } else {
            // iPhone 竖屏：照 Safari 的「顶部」布局，「<」在底栏，系统返回按钮藏起来。
            content
                .overlay { addressResults }
                .navigationBarBackButtonHidden(true)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { phoneTopBar }
                .toolbar { phoneBottomBar }
        }
    }

    /// 地址栏编辑时盖在页面上的结果：没改过路径时列模式和最近打开，改了就按输入搜。
    @ViewBuilder
    private var addressResults: some View {
        if model.addressEditing {
            QuickOpenList(
                query: model.addressQuery,
                mode: Binding(get: { model.quickOpenMode }, set: { model.quickOpenMode = $0 })
            ) {
                model.endAddressEditing()
            }
        }
    }

    /// 编辑地址栏时照 Safari：「≡」让位，右边的「+」换成「取消」，输入框占满中间。
    @ToolbarContentBuilder
    private var phoneTopBar: some ToolbarContent {
        if !model.addressEditing {
            ToolbarItem(placement: .topBarLeading) { PageMenu(kind: kind, showsFind: $showsFind) }
        }
        ToolbarItem(placement: .principal) { AddressBar() }
        ToolbarItem(placement: .topBarTrailing) {
            if model.addressEditing {
                Button("取消") { model.endAddressEditing() }
            } else {
                NewTabButton()
            }
        }
    }

    /// 照 Safari 的一整条：四个按钮放进同一个工具栏项，系统给这一项套一整块玻璃。
    /// 分成几个 ToolbarItem 的话每个按钮各自一块玻璃；放进同一个 ToolbarItemGroup、中间加 Spacer 也一样（模拟器上试过）。
    /// 工具栏按内容的理想宽度排这一项，Spacer 只取最小长度，所以按钮间距用 minLength 撑开。
    @ToolbarContentBuilder
    private var phoneBottomBar: some ToolbarContent {
        ToolbarItem(placement: .bottomBar) {
            HStack(spacing: 0) {
                UpButton()
                Spacer(minLength: 40)
                ShareButton(kind: kind)
                Spacer(minLength: 40)
                PreviewButton(kind: kind)
                Spacer(minLength: 40)
                TabsButton()
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .padding(.horizontal, 12)
        }
    }

    @ToolbarContentBuilder
    private var wideToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            if sizeClass != .regular {
                // iPhone 横屏没有分栏，这个按钮整页弹出文件树，同 Safari 横屏时的书签按钮。
                Button("文件", systemImage: "sidebar.left") { model.sheet = .files }
            }
            UpButton()
            if sizeClass == .regular {
                CloseTabButton()
            }
        }
        ToolbarItem(placement: .principal) { AddressBar() }
        if model.addressEditing {
            ToolbarItem(placement: .topBarTrailing) {
                Button("取消") { model.endAddressEditing() }
            }
        }
        ToolbarItem(placement: .topBarTrailing) { PageMenu(kind: kind, showsFind: $showsFind) }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItemGroup(placement: .topBarTrailing) {
            ShareButton(kind: kind)
            PreviewButton(kind: kind)
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItemGroup(placement: .topBarTrailing) {
            NewTabButton()
            TabsButton()
        }
    }
}

/// iPhone 只有文件树时（没有打开的文稿）：照备忘录。右上角「新建文件夹」和「⋯」（设置），底栏是搜索框和「新建文稿」。
/// 这时还没有标签页，所以没有标签页按钮。搜索框里出来的是快速打开，和地址栏是同一套内容。
struct NotesChrome: ViewModifier {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var searching = false
    @State private var mode: QuickOpenMode = .files

    func body(content: Content) -> some View {
        content
            .overlay {
                if searching {
                    QuickOpenList(query: query, mode: $mode) {
                        searching = false
                        query = ""
                    }
                }
            }
            .searchable(text: $query, isPresented: $searching, prompt: "转到文件，输入 % 搜索全文")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("新建文件夹", systemImage: "folder.badge.plus") {
                        model.createFolder(in: model.workspaces[0].name)
                    }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    SettingsButton()
                }
            }
            .toolbar {
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
                ToolbarSpacer(.fixed, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button("新建文稿", systemImage: "square.and.pencil") {
                        model.createDocument(in: model.workspaces[0].name)
                    }
                }
            }
    }
}

/// 设置用三个点的图标，不用文字。
struct SettingsButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("设置", systemImage: "ellipsis") { model.sheet = .settings }
    }
}

/// 「<」：轻点回到文件树，并露出这篇文稿；长按列出它所在的各级文件夹，选了就回到文件树并展开到那一级。
struct UpButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            ForEach(model.upLevels) { level in
                Button(level.title, systemImage: "folder") { model.reveal(level.folder) }
            }
        } label: {
            Label("上一级", systemImage: "chevron.backward")
        } primaryAction: {
            model.up()
        }
        .disabled(model.currentDocument == nil)
    }
}

/// 地址栏：平时显示相对工作区根目录的路径，文件夹部分变淡、文档名加粗，放不下从前面截短，先保住文档名。
/// 轻点就地变成输入框（`AddressField`），长按是拷贝路径、改名、移动和标签页的操作。
struct AddressBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.addressEditing {
            AddressField()
        } else {
            idle
        }
    }

    private var idle: some View {
        Menu {
            if let path = model.currentDocument {
                Button("拷贝路径", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = Paths.relative(path)
                }
                Button("改名…", systemImage: "pencil") {}
                    .disabled(true)
                Button("移动…", systemImage: "folder") {}
                    .disabled(true)
                Divider()
            }
            Menu("切换标签页", systemImage: "arrow.left.arrow.right") {
                ForEach(model.tabs) { tab in
                    Button(model.title(of: tab), systemImage: model.kind(of: tab).symbol) {
                        model.select(tab.id)
                    }
                    .disabled(tab.id == model.selectedID)
                }
            }
            Button("显示全部标签页", systemImage: "square.on.square") { model.showsOverview = true }
            Button("关闭标签页", systemImage: "xmark", role: .destructive) { model.closeCurrent() }
        } label: {
            Group {
                if let path = model.currentDocument {
                    Text(Self.styledPath(Paths.relative(path)))
                        .truncationMode(.head)
                } else {
                    // 首页照 Safari 起始页的地址栏：空着，只有提示。
                    Label("搜索文件或全文", systemImage: "magnifyingglass")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .font(.subheadline)
            .padding(.horizontal, 16)
            .frame(minWidth: 180, maxWidth: 420, minHeight: 44)
            // 导航栏中间的项不会自动套玻璃（试过 sharedBackgroundVisibility(.visible)，没有效果），这里自己套一层胶囊。
            .glassEffect(.regular, in: Capsule())
        } primaryAction: {
            model.beginAddressEditing()
        }
    }

    /// 「资料/人物小传.md」：文件夹部分变淡，文档名加粗。
    static func styledPath(_ relative: String) -> AttributedString {
        let folder = Paths.parent(of: relative)
        var head = AttributedString(folder.isEmpty ? "" : folder + "/")
        head.foregroundColor = .secondary
        var name = AttributedString(Paths.name(of: relative))
        name.font = .subheadline.weight(.semibold)
        return head + name
    }
}

/// 编辑中的地址栏，照 Safari：就地变成输入框，填好完整的相对路径并全选。
/// 直接打字就替换成搜索词；也可以手改路径，回车按路径打开。
struct AddressField: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        PathTextField(text: $model.addressText, placeholder: "搜索文件或全文") {
            model.submitAddress()
        }
        .padding(.horizontal, 16)
        .frame(minWidth: 260, maxWidth: 420, minHeight: 44)
        .glassEffect(.regular, in: Capsule())
    }
}

/// 地址栏的输入框用系统的 UITextField：放进窗口时自己成为第一响应者并全选。
/// SwiftUI 的 TextField 放在导航栏中间时，用 FocusState 设不上焦点（模拟器上试过立即设、延迟 150 毫秒再设，都不生效）。
struct PathTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void

    func makeUIView(context: Context) -> FocusOnShowTextField {
        let field = FocusOnShowTextField()
        field.text = text
        field.placeholder = placeholder
        field.font = .preferredFont(forTextStyle: .subheadline)
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .go
        field.clearButtonMode = .whileEditing
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.textChanged(_:)), for: .editingChanged)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: FocusOnShowTextField, context: Context) {
        context.coordinator.parent = self
        if field.text != text { field.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PathTextField

        init(parent: PathTextField) { self.parent = parent }

        @objc func textChanged(_ field: UITextField) {
            parent.text = field.text ?? ""
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }
    }
}

final class FocusOnShowTextField: UITextField {
    private var focusedOnce = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !focusedOnce else { return }
        focusedOnce = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.becomeFirstResponder() else { return }
            // 全选但不弹编辑菜单，同 Safari 点地址栏。
            self.selectedTextRange = self.textRange(from: self.beginningOfDocument, to: self.endOfDocument)
        }
    }
}

/// 「≡」：文稿页是查找、大纲；首页是新建；都有设置。
struct PageMenu: View {
    let kind: PageKind
    @Binding var showsFind: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            if kind.documentPath != nil {
                Button("在文稿中查找", systemImage: "magnifyingglass") { showsFind = true }
                    .disabled(model.currentDisplay == .preview)
                Button("大纲", systemImage: "list.bullet.indent") { model.sheet = .outline }
            } else {
                Button("新建文稿", systemImage: "square.and.pencil") { model.createDocument(in: model.currentFolder) }
                Button("新建文件夹", systemImage: "folder.badge.plus") { model.createFolder(in: model.currentFolder) }
            }
            Divider()
            Button("设置", systemImage: "gearshape") { model.sheet = .settings }
        } label: {
            Label("菜单", systemImage: "line.3.horizontal")
        }
    }
}

/// 「预览」：轻点按设置里的方式，长按临时换另外两种。
struct PreviewButton: View {
    let kind: PageKind
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let regular = sizeClass == .regular
        let others = PreviewMode.allCases.filter { $0 != model.previewMode && (regular || $0 != .split) }
        Menu {
            ForEach(others) { mode in
                Button(mode.rawValue) { model.showPreview(mode, regularWidth: regular) }
            }
        } label: {
            Label("预览", systemImage: model.currentDisplay == .edit ? "book" : "book.fill")
        } primaryAction: {
            model.tapPreview(regularWidth: regular)
        }
        .disabled(kind.documentPath == nil)
    }
}

struct ShareButton: View {
    let kind: PageKind
    @Environment(AppModel.self) private var model

    var body: some View {
        if let path = kind.documentPath {
            ShareLink(item: model.texts[path] ?? "", preview: SharePreview(Paths.name(of: path))) {
                Label("分享", systemImage: "square.and.arrow.up")
            }
        } else {
            Button("分享", systemImage: "square.and.arrow.up") {}
                .disabled(true)
        }
    }
}

struct NewTabButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("新标签页", systemImage: "plus") { model.newTab() }
    }
}

struct CloseTabButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("关闭标签页", systemImage: "xmark") { model.closeCurrent() }
    }
}

struct TabsButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button("标签页", systemImage: "square.on.square") { model.showsOverview = true }
    }
}

/// 标签条，照 Safari 横屏和 iPad 的样子：一条浅灰的胶囊轨道，标签页平分宽度；
/// 当前标签页是浮起来的胶囊（浅色下白色，深色下比轨道亮一档的灰），关闭按钮在它左边。标签页多了就横向滚动。自绘。
struct TabStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { geometry in
            let count = CGFloat(max(model.tabs.count, 1))
            let width = max(160, (geometry.size.width - 8) / count)
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(model.tabs) { tab in
                        TabSegment(tab: tab, selected: tab.id == model.selectedID)
                            .frame(width: width)
                    }
                }
                .padding(4)
            }
            .scrollIndicators(.hidden)
            .background(Color(.tertiarySystemFill), in: Capsule())
        }
        .frame(height: 44)
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }
}

struct TabSegment: View {
    let tab: BrowserTab
    let selected: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: model.kind(of: tab).symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(model.title(of: tab))
                .lineLimit(1)
        }
        .font(.subheadline.weight(selected ? .semibold : .regular))
        .padding(.horizontal, 34)
        .frame(maxWidth: .infinity, minHeight: 36)
        .overlay(alignment: .leading) {
            if selected {
                Button {
                    model.close(tab.id)
                } label: {
                    // 照 Safari：单色的实心圆，叉是镂空的，透出标签页的底色。
                    // 浅色下黑圆白叉，深色下白圆灰叉，不用另外配色。
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .padding(.leading, 6)
                .accessibilityLabel("关闭标签页")
            }
        }
        .background {
            if selected {
                // 浅色下白底加淡阴影；深色下比轨道亮一档，四周一圈深色细边，同 Safari。
                Capsule()
                    .fill(Color(.tertiarySystemBackground))
                    .overlay {
                        if colorScheme == .dark {
                            Capsule().strokeBorder(.black.opacity(0.6), lineWidth: 1)
                        }
                    }
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
            }
        }
        .contentShape(Capsule())
        .onTapGesture { model.select(tab.id) }
        .contextMenu {
            Button("关闭标签页", systemImage: "xmark") { model.close(tab.id) }
        }
    }
}
