# 实验 05：Safari 式标签页与新版主界面原型

**2026-12-07 作者在真机上试用后，主界面设计定稿（ADR-006）。原型到此冻结，不再修改；正式工程照它的设计重新实现，
下面清单里的手感项留到正式工程里再验。**

**状态：2026-12-07 完成第四轮「纯 SwiftUI + Liquid Glass 重构」（按新版手绘草图与决策定案，最低系统 iOS / iPadOS 27.2）。
使用 Xcode 27.2 零警告构建通过，已在 iPhone 17 竖屏、iPhone 18 Pro Max 横屏与 iPad Pro 13 英寸 M5（浅/深色）模拟器验证核心界面与交互路径；
真机手感、中文 IME 组字、拖拽重排与 iPhone Duo 折叠形态待按下方清单在真机验收。**

**2026-12-12 临时复测（覆盖上面的冻结约定）：** 核对 iOS 27 `.reorderable()` 松手时「缩成一个点」是否由当时的写法引起。
标签条改为 `ForEach(tabs)` 直接遍历 `[BrowserTab]`，两处 `move` 闭包都不再套 `withAnimation`，卡片上多余的 `.id` 也去掉了；
设置里新增「拖拽排序时显示长按菜单」开关，用来对比挂不挂 `.contextMenu`。

**结论：不是我们的写法，是 SwiftUI 落位动画的缺陷。** 在 iPhone 13 mini（iOS 27.3）上，开关不影响；反方向（从右往左、从下往上）正常，
从前往后拖松手时卡片会缩小消失约 0.4 秒再从落点出现。另做了一个只含 `@State` 数组、`ForEach(items).reorderable()`、
`reorderContainer` 直接改数组的官方最小示例，在 iOS 27.2 模拟器上同样复现，排除了 `.contextMenu`、`withAnimation`、`enumerated()`
和额外 `.id`。正式 App 继续用 `UICollectionView` 的拖拽实现。详见 `docs/decisions.md` 与 `docs/safari-tabs.md`。

**2026-12-13 二次定位与对照（继续在实验 05 验证）：** 逐帧对照 10 种容器与官方 WWDC26（Session 269 / 271）原样写法后，
确认上述前向拖拽落位缺陷**仅发生在 `Lazy*` 容器（`LazyVGrid`、`LazyVStack`、`LazyHStack`）**；
所有非 Lazy 容器（`HStack`、`VStack`、自定义 `Layout`）与 `List` 在 iOS 27.2 模拟器上即使挂 `.contextMenu`、长按出菜单后再拖，
前向与后向落位均无消失或闪烁。
- `TabOverviewView.swift` 新增自定义非 Lazy 多列网格 `TabOverviewGridLayout`（`Layout` 协议）替代 `LazyVGrid`，
  并在设置里增加「总览用自定义非 Lazy 网格」开关（默认开启，可关掉与 `LazyVGrid` 现场对照）。
- iOS 27.2 模拟器（iPhone 13 mini，5 个标签页含奇数末行、开启 `.contextMenu`）逐帧实测：
  跨行从第 1 行第 1 列拖到第 2 行第 2 列时卡片平滑放大落回空位，未再出现缩小淡出与约 0.5 秒空白。
- 真机手感、iPad 3 列横卡与多标签页下的性能尚未在真机验收（未验证）。

没有真实的编辑器和预览（编辑使用系统 `TextEditor`，预览为轻量逐行 Markdown 替身），Git 工作台为纯内存模拟的完整原型 UI（不链接 libgit2），只为验证外壳架构、导航流与视觉层次。

## 第四轮重构改动要点（2026-12-07）

| 改动点 | 做法 | 模拟器上看到的 |
| --- | --- | --- |
| 回归纯 SwiftUI 架构与流畅动画 | 移除第三轮庞大的 UIKit `UISplitViewController` / `TabNavigationController` 外壳，改由纯 SwiftUI `NavigationSplitView` + `GlassEffectContainer` + `.snappy` 动画承载；仅地址栏编辑输入框用轻量 `UIViewRepresentable` 包装 `UITextField` 保证自动聚焦全选与回车提交 | 布局代码大幅收拢，顶栏、标签条、总览与轻提示过渡自然顺滑 |
| 单一标签页体系 + 「斟酌」起始页 | 取消「备忘录式只有文件树」状态；首次启动、新建标签页及关掉最后一个标签页均停在「斟酌」欢迎页（启动［新建文件/打开文件夹/克隆 Git 仓库］、收藏、最近、Git 仓库快捷入口） | 状态切换彻底简单统一，不再出现大标题折叠错乱 |
| 顶栏独立文件树按钮 + 修复路径直达 | 「显示文件树」独立为搜索胶囊左侧的圆形液态玻璃按钮；重构 `resolvePath(_:)` 支持完整路径、前导 `/` 与 `./`、相对文稿 `..`、跨工作区后缀、省略 `.md` 与文件夹定位，结果首行高亮「路径直达」 | 在起始页输入 `docs/scope.md` 即时提示「打开文稿：scope.md（MDMdE/docs/scope.md）」，回车直达打开 |
| 底栏 5 键与 `<` `>` 三种模式 | iPhone 竖屏底栏为一整条 5 键连续玻璃胶囊（`<` `>` `≡` `👁` `⧉`）；`<` `>` 支持「返回路径上一级 / 返回上一个文件 / 切换标签页」，在「切换标签页」最右侧时 `>` 自动变形为 `+` 新建标签页 | `< >` 禁用态、长按菜单与最右侧 `>` → `+` 形态均显示正常 |
| 修复 iPad 侧边栏打开时标签条溢宽 + 浮层侧边栏 | 宽屏/横屏极简 `TabStripView`（`GlassEffectContainer` + `matchedGeometryEffect`）原生放在 `NavigationSplitView` 的 `detail` 列 `.safeAreaInset(edge: .top)` 内；iPad 横屏用 `.balanced` 并排，iPad 竖屏与大屏 iPhone 横屏（`regular × compact`）用默认收起的 `.prominentDetail` 浮层侧边栏；切标签页/开总览/开浮层时主动收起软键盘 | iPad 侧边栏并排打开时，地址栏精确居中，3 个标签页的标签条与详情列宽度严丝合缝（浅/深色均清晰）；大屏 iPhone 横屏默认全宽，点 `◫` 滑出浮层侧边栏 |
| 文件树浮层与完整长按菜单 | 窄屏以 `.sheet(.fraction(0.92), .large)` 弹出并在顶部露出原界面，右上角带 `×` 关闭；底栏提供 `Git`（选根文件夹）、`选择`（多选批处理）、`新建文件（最后打开处）` 与 `新建文件夹`；文件与文件夹长按菜单顶部用 `ControlGroup(.palette)` 展示 `[拷贝 \| 移动 \| 共享]` | 顶部微露原界面与草图一致，底栏按钮与 Git 状态角标（`M`/`C`/星标）清晰对齐 |
| Git 独立标签页（原型 UI） | 参考 VS Code Source Control 与 Xed-Editor：独立标签页承载多仓库切换、同步快捷栏、更改/暂存/AI 说明/Amend/冲突逐块解决、分支轨道提交图与单文件时间线、分支/远程/标签、储藏与词级自动换行 Diff | iPhone 与 iPad 上更改、时间线筛选、提交图与总览缩略图均清晰可读 |
| Safari 式总览（不含标签页分组） | 实时 `.ultraThinMaterial` 全屏覆盖层，区分 起始页 / 编辑 / 预览 / 并排 / Git / 差异 缩略图，支持搜索与 iOS 27 `.reorderable()` 重排，去掉标签页分组 | iPhone 2 列竖卡与宽屏 3 列横卡均对齐工整，Git 卡片一眼可辨 |

## 原型文件结构

| 文件 | 内容 |
| --- | --- |
| `App.swift` | `@main` 入口与外接键盘快捷键（`⌘T`、`⇧⌘T`、`⌘W`、`⌘N`、`⌘L`、`⌘P`、`⇧⌘F`、`⇧⌘G`、`⇧⌘P`、`⇧⌘[`、`⇧⌘]`） |
| `Model.swift` | 核心状态模型：单一标签页体系、逐标签历史栈、3 种 `< >` 行为、路径直达解析 `resolvePath`、文件树 CRUD、引用查找、收藏/最近持久化 |
| `GitModel.swift` | Git 原型数据引擎：多仓库状态、暂存/冲突/提交/分支/远程/标签/储藏操作、单文件时间线过滤与行级/词级 `LineDiff` |
| `SampleData.swift` | 4 个样例工作区（`我的小说` 本机、`MDMdE` Git、`技术博客` Git、`随笔` iCloud）与含相对链接的样例文稿 |
| `WorkspaceShell.swift` | 响应式纯 SwiftUI 主外壳：`horizontalSizeClass == .regular` 走 `NavigationSplitView`（iPad 横屏并排、iPad 竖屏与大屏 iPhone 横屏走默认收起的浮层侧边栏），Compact 走单列 + 92% 浮层文件树，托管总览、Toast 与各类弹窗 |
| `AddressBarView.swift` | 窄屏顶栏（独立文件树钮 + 地址胶囊）、宽屏顶栏（`[侧边栏] [< >] [居中地址栏] [≡ 👁 ⧉]`）、长按菜单、自动全选输入框与 `QuickOpenOverlay`（路径直达 + 全局搜索替换） |
| `BottomActionBar.swift` | iPhone 竖屏 5 键液态玻璃底栏、`< >` 三模式按钮（含最右 `>` → `+` 变形）、`≡`、`👁`、`⧉` 原子组件 |
| `TabStripView.swift` | 纯 SwiftUI 极简标签条（`matchedGeometryEffect` 滑动选中、左侧 `×`、发丝分隔线、`.reorderable()` 重排、长按菜单） |
| `StartPageView.swift` | 「斟酌」起始页（启动、收藏、最近、Git 仓库、最近关闭）与通用 `DocumentRow` |
| `FileTreeView.swift` | 文件树浮层/侧边栏：可收起工作区、就地展开文件夹、多选批处理、底栏（Git / 选择 / 新建文件 / 新建文件夹）与文件/文件夹完整长按菜单 |
| `DocumentView.swift` | 文稿编辑（含系统查找与 Git 实时联动）、GFM 替身预览（点相对链接开新标签页）与宽屏并排视图 |
| `GitTabView.swift` | VS Code + Xed-Editor 风格 Git 独立标签页（更改/冲突解决、分支轨道提交图与单文件时间线、分支/远程/标签、储藏、仓库设置） |
| `GitDiffView.swift` | 面向 Markdown 写作的自动换行词级 Diff 视图（宽屏支持统一/并排切换，可独立成标签页） |
| `TabOverviewView.swift` | Safari 式标签页总览（实时毛玻璃、多类型卡片缩略图、搜索过滤、`.reorderable()` 拖拽重排，无分组） |
| `SheetsView.swift` | 设置面板（`< >` 三模式、预览方式、标签条选项）、大纲、查找文件引用、移动/拷贝目录选择器、克隆 Git 仓库、打开文件夹、共享/导出 |

## 怎么跑

```bash
cd spikes/05-tabs-ui
xcodegen generate
open TabsSpike.xcodeproj
```

命令行构建（模拟器）：

```bash
cd spikes/05-tabs-ui
xcodebuild -scheme TabsSpike -destination 'generic/platform=iOS Simulator' build
```

如需清掉记忆的标签页、收藏与展开状态回到首次启动：

```bash
xcrun simctl launch --terminate-running-process booted io.github.mr-drinking.mdmde.spike.TabsSpike -spikeResetState
```

## 需要人在真机上验收的清单

2026-12-07 起这份清单不在原型上做：设计已在真机上认可，下面的手感项在正式工程里重新实现之后再验。

- **地址栏输入路径与中文 IME**：分别测试输入 `docs/scope.md`、`MDMdE/docs/scope.md`、`/我的小说/第一章`、`../第二章.md`、`我的小说/资料`（文件夹）与不存在路径，确认拼音组字过程不跳光标、键盘「前往/回车」稳定直达。
- **`<` 与 `>` 三种模式与动画**：在设置中依次切换「返回路径上一级」「返回上一个文件」「切换标签页」，验证轻点零延迟、长按菜单弹出稳定、以及「切换标签页」最右侧 `>` 变形为 `+` 的符号过渡与长按恢复最近关闭标签页。
- **iPhone 文件树浮层与双长按菜单**：检查 92% 浮层拖动到全屏及下拉关闭手感；长按文件与文件夹确认顶部三图标栏 `[拷贝 | 移动 | 共享]`、查找引用、打开时间线、多选批处理与底栏 Git 根文件夹菜单。
- **iPad 侧边栏开关与旋转**：在 iPad 横竖屏之间旋转并反复开合侧边栏，确认横屏并排（`.balanced`）与竖屏浮层（`.prominentDetail`）过渡自然、顶部地址胶囊始终居中、标签条宽度随侧边栏开合实时平滑缩放无溢出。
- **标签条与总览交互**：测试标签条 `.matchedGeometryEffect` 切换动画、多标签横向滚动、总览实时毛玻璃淡入淡出，以及两处的 `.reorderable()` 长按拖拽重排手感。
- **拖拽排序 + 长按菜单（2026-12-12 复测）**：在设置里开关「拖拽排序时显示长按菜单」，分别拖动标签条和总览卡片。确认顺序落对、松手时卡片是否还会缩成一个点，以及长按菜单还能不能正常弹出。
  - 已验证：从右往左、从下往上拖动正常；反方向松手时卡片缩小消失约 0.4 秒再出现，开关菜单不影响。官方最小写法也能复现，不再在本实验里找 SwiftUI 侧的绕法。
- **Git 独立标签页完整流程**：试用暂存/取消暂存、AI 生成说明、冲突逐块解决、提交、提交图与单文件时间线筛选、词级自动换行 Diff（含统一/并排切换）、分支切换/新建/合并、储藏应用/弹出与克隆仓库动画。
- **iPhone Duo、无障碍与外接键盘**：在 iPhone Duo 折叠/展开态检查竖排栏表现；检查深色/纯黑对比度、动态大字体、VoiceOver 焦点顺序及全部外接键盘快捷键。
