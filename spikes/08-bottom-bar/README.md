# 实验 08：底栏 5 个按钮用系统工具栏还是自拼玻璃胶囊

## 要回答的问题

窄屏底栏（返回、前进、更多、预览、标签页）在常驻文件面板的最低一档里，用哪种做法最像系统 App、手感最好：

- **A**：`ToolbarItemGroup(placement: .bottomBar)` 放 5 个按钮，系统自动把一组按钮垫在一块玻璃上，胶囊多宽、按钮怎么分布由系统决定。
- **A′**：同上，中间插 `ToolbarSpacer(.flexible, placement: .bottomBar)` 拆成 2 + 3 两组（宽屏顶栏现在就是这样两个胶囊）。
- **B**：`HStack` 等分 5 个按钮，整条用 `.glassEffect(.regular.interactive(), in: .capsule)` 垫一块玻璃，用 `safeAreaBar(edge: .bottom)` 放到底部，撑满整行、间距相等。

每种都能放在「常驻 sheet 的最低一档」（正式工程现在的位置）或「主界面底部」（不用 sheet）。

## 用法

顶上的分段控件切 A / A′ / B；右上角「选项」菜单改位置、最低一档高度（56–80pt，正式工程 66pt）、拖动条显示与否、B 胶囊左右留白。
5 个按钮和正式工程一样是带轻点动作的菜单：轻点执行，按住弹菜单；正文顶部的卡片显示上一次点到了哪个按钮。

```bash
cd spikes/08-bottom-bar && xcodegen generate && xcodebuild -scheme BottomBarTest -destination 'generic/platform=iOS Simulator' build
```

模拟器截图可用启动参数直接进某个状态：`-variant toolbar|toolbarSplit|glassCapsule`、`-placement sheet|main`、`-detent medium|large`、`-height 66`、`-dragIndicator hidden`。

## 模拟器上看到的（2026-12-09，iPhone 13 mini，iOS 27.2）

- 主界面底部：三种都正常。A 是居中的一块胶囊，宽度随按钮数；A′ 是左右两块；B 撑满整行。
- 常驻 sheet、最低一档 66pt：A、A′、B 的玻璃都叠在 sheet 自己的玻璃上（玻璃套玻璃），拖动条压在按钮的上沿。
- 最低一档调到 80pt：B 的胶囊贴着 sheet 底部，拖动条有了空间；A 的工具栏位置不变，仍靠上、拖动条仍压着，下面空出一截。
- 上拉到中等高度：A、B 都留在 sheet 底部，文件列表从按钮下面滚过。
- 深色模式下三种都正常。

手感、玻璃的折射和按压反馈要在真机上看，以上未验证。

## 结论（2026-12-09）

作者看过测试包后选 **B**，并定最低一档 80pt（拖动条在胶囊上方，不压住它）。已在正式工程 0.1.5实现，记入 `docs/decisions.md` ADR-006 的补记。
作者又定：收在最低一档时不再在面板里套第二层胶囊（两层圆角对不齐），面板本身就是那块胶囊，拖动条和按钮都在里面，上拉后控制栏才垫上自己的玻璃。
搬进正式工程时又查出一个坑：`safeAreaBar` 挂在 sheet 的 `NavigationStack` 外面时，列表滚到底最后一行仍压在栏下面，要挂在导航栈里面的列表上（`docs/pitfalls.md`）。

实验到此冻结。
