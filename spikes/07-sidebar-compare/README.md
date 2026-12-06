# 实验 07：同一个侧边栏在 iPad 与 iPhone 上的原生表现对照

**状态（2026-12-07）：主界面已定用 SwiftUI `NavigationSplitView`（ADR-006），这个对照实验不再继续，留作参考。**

## 要回答的问题

1. 同一份文件树侧边栏放到 **UIKit `UISplitViewController`** 里，在 iPad 横屏（`.tile` 并排）、iPad 竖屏（`.overlay` 浮层）、iPad 窄分屏（`compact`）与 iPhone 竖屏/横屏（自动折叠成单列导航栈）下的实际交互、正文是否重排、以及手势手感有何区别？
2. 若通过公开的 `traitOverrides.horizontalSizeClass = .regular` 强行让 iPhone 不折叠、继续弹出浮层侧边栏，实际体验与视觉占比究竟如何？
3. 同一份数据源放到 **SwiftUI `NavigationSplitView`** 与 **iOS 27 `UITabBarController`（`.tabSidebar` + `sidebar.preferredPlacement`）** 里，在 iPad 与 iPhone（含 iPhone Duo 展开态）上的实际退化规则有什么差异？

## App 内置三种原生方案（共享同一份展开状态与选中文档）

在任意页面的右上角点「方案」菜单即可实时切换：

1. **UIKit 分栏（MDMdE 文件树）**：`UISplitViewController(style: .doubleColumn)`，`.primary` 放共享文件树，`.secondary` 放宽屏详情页，`.compact` 放独立窄屏导航栈。支持实时切换 `preferredSplitBehavior`（自适应 / `.automatic` / `.tile` / `.overlay` / `.displace`），并附带「强制 Regular 不折叠」开关用于直观对比。
2. **SwiftUI 分栏**：纯 SwiftUI `NavigationSplitView`，复用同一份 `FileTreeView`，可切换 `.automatic` / `.balanced` / `.prominentDetail` 样式对照旋转与折叠行为。
3. **iOS 27 标签侧边栏**：`UITabBarController`（`mode = .tabSidebar`），用 `UITab` 与 `UITabGroup`（`.rootSection`）承载分区与工作区；页面内可直接切换 `sidebar.preferredPlacement`（`.automatic` / `.sidebar` / `.tabBar`）与 `sidebar.preferredLayout`（`.automatic` / `.overlap` / `.tile`），并实时观察 `sidebar.isAvailable` 及代理回调。

每个详情页顶部都带一张**实时诊断卡**，直接显示当前视图的 `horizontalSizeClass`、`verticalSizeClass`、容器实际宽高、`isCollapsed`、`splitBehavior`、`displayMode` 或 `sidebar.isAvailable`，全程不读取 `userInterfaceIdiom`、屏幕方向或 `UIScreen.main`。

## 怎么跑

```bash
cd spikes/07-sidebar-compare
xcodegen generate
open SidebarCompare.xcodeproj
```

命令行构建（模拟器）：

```bash
cd spikes/07-sidebar-compare
xcodebuild -scheme SidebarCompare -destination 'generic/platform=iOS Simulator' build
```

建议同时在 **iPad 模拟器（切换横屏、竖屏、分屏小窗）** 与 **iPhone 模拟器（竖屏、横屏、iPhone Duo 展开）** 运行对比。

## 需要人在真机上验收的清单

- **iPad 横竖屏旋转与分屏缩放**：在 UIKit 分栏和 SwiftUI 分栏下旋转设备或拖动台前调度窗口，确认 `.tile`（正文重排）与 `.overlay`（内容压暗、正文行宽不变）过渡是否顺滑，窗口拉窄进入 Compact 时是否自然折叠为单列栈。
- **iPhone 交互式侧滑返回**：在 Compact 折叠态下从左边缘向右滑动退回文件树根页，检查跟手度与中途取消回弹。
- **iPhone 强行 Regular 实验对照**：在方案一菜单打开「强行 Regular 不折叠」开关，在真机宽度下直观看侧边栏覆盖比例、软键盘及弹出菜单是否错乱。
- **iOS 27 `UITabBarController.Sidebar` 跨形态表现**：分别在 iPhone 竖屏、iPhone 横屏、iPhone Duo 展开态与 iPad 上切换 `preferredPlacement = .sidebar` 与 `.tabBar`，记录 `sidebar.isAvailable` 与侧边栏/底部栏的实际形态（未在真机与 Duo 实测）。
