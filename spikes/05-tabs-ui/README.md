# 实验 05：Safari 式标签页

**状态：2026-12-06 按定下的主界面（`docs/safari-tabs.md`）重写。用 Xcode 27.2 构建通过，在 iPhone 18 Pro 模拟器
（iOS 27.2）上走通了竖屏、横屏，在 iPad Air 11 英寸（M4）模拟器（iOS 27.2）上看了横屏、竖屏。** 没有真实的编辑器和预览：
编辑是系统的 `TextEditor`，预览是逐行认标题、列表的替身，只为试外壳的交互。标签条和总览这一块没有可以直接复用的轮子，要自己画。

## 要回答的问题（结论写进 `docs/decisions.md` 的 ADR-006）

1. 「文件树只有一页、『<』回到文件树并露出文稿、链接在新标签页里打开」这套模型用起来顺不顺？
2. iPhone 竖屏「顶部地址栏 + 底部工具栏 + 总览网格」够不够用，要不要像横屏一样加标签条？
3. 只有文件树（照备忘录）与标签页（照 Safari）两种状态之间来回，是否自然？

预览默认独立还是并排，已经定为设置里的选项（默认在当前标签页切换），不再是这个实验的问题。

## 原型里有什么

| 文件 | 内容 |
| --- | --- |
| `Model.swift` | 标签页模型：首页之下只有文稿一层，同一篇文稿只开一个标签页，链接开新标签页并记下来源，预览的三种方式；文件树的展开状态（存进 UserDefaults） |
| `Chrome.swift` | 栏：iPhone 竖屏照 Safari「顶部」布局，横屏和 iPad 照 Safari 横屏，只有文件树时照备忘录；地址栏的显示与就地编辑；标签条 |
| `Pages.swift` | 首页（文件树，就地展开）、文稿页，以及预览的替身 |
| `Sheets.swift` | 快速打开的内容（转到文件、全局搜索）、标签页总览（缩略图卡片）、iPhone 横屏的文件树面板、设置、大纲 |
| `App.swift` | 两种状态的切换；iPad 的侧边栏，横屏和内容并排，竖屏盖在内容上；iPhone 上强行用侧边栏的实验 |
| `SampleData.swift` | 三个假工作区，文稿里有相对链接 |

## 模拟器上已经走通的

iPhone 18 Pro（iOS 27.2）：

- 启动时只有文件树，样子同备忘录：右上角「新建文件夹」和「⋯」，底栏搜索框和「新建文稿」，没有标签页按钮。
- 文件夹就地展开；重新启动 App 后展开状态还在（同一台模拟器上）。
- 点文稿开第一个标签页，换成 Safari 那套栏；地址栏显示「资料/人物小传.md」，文件夹部分变淡、文档名加粗。
- 「<」回到文件树，「资料」仍展开着，停在这篇文稿附近。「+」新开的标签页停在首页，地址栏只显示「搜索文件或全文」。
- 「预览」轻点在当前标签页切换；预览里点链接在新标签页打开；在总览里关掉它，回到打开它的标签页。
- 地址栏轻点就地变成输入框，填好完整的相对路径并全选；下面列两种模式和最近打开的文稿。
  打字替换掉路径后按文件名模糊匹配，拼音还在组字时也能匹配；「取消」回到原样。
- 底栏是 Safari 那样的一整条玻璃，四个按钮均匀排开。
- 标签页总览：整屏，两列缩略图卡片，底栏「+」、标签页数、蓝色完成。关掉全部标签页，总览自动收起，回到只有文件树的样子。
- 横屏：按钮移到顶部一行，下面是 Safari 样式的标签条；文件树按钮整页弹出文件树。

iPad Air 11 英寸（M4，iOS 27.2）：

- 横屏侧边栏常开，和内容并排；竖屏收起，点侧边栏按钮时盖在内容上，内容压暗、宽度不变，同 Safari 竖屏；
  从侧边栏打开文稿，侧边栏收回。
- 侧边栏的文件树里，当前文稿高亮；工具栏是「<」「×」、地址栏、「≡」、分享、预览、「+」、标签页，下面是标签条。
- 深色模式：标签条照深色的 Safari 改过（当前标签页比轨道亮一档，关闭按钮是白圆、叉镂空）；总览、文件树、工具栏
  用的都是系统颜色，深色下正常。

iPhone 这次没在深色下看：模拟器内存不够再开一台。iPhone 独有的几屏（只有文件树时、竖屏文稿页）只用了系统颜色，
标签条和总览与 iPad 是同一份代码。

## 实验：iPhone 上强行用盖上来的侧边栏

设置 →「实验」→「iPhone 上用盖上来的侧边栏」，默认关。打开后 iPhone 上也用 iPad 竖屏那种盖在内容上的文件树
（iPhone 18 Pro，iOS 27.0 模拟器上试过）：

- 做法：给分栏视图套 `.environment(\.horizontalSizeClass, .regular)`，样式用 `.prominentDetail`。分栏视图就不再折叠成
  导航栈，竖屏、横屏都是文件树盖在内容上，后面压暗，点压暗的地方收起。没有自绘，用的都是系统分栏视图。
- 两栏里面的尺寸类也跟着变成 regular，栏会按 iPad 排：竖屏没有底栏，地址栏被挤掉，放不下的按钮收进「⋯」。
  在栏里面再套 `.environment(\.horizontalSizeClass, .compact)` 不管用（分栏视图给两栏重新设了尺寸类），要靠自己的标记
  （`forcesPhoneChrome`）让栏照 iPhone 的排。这样竖屏是原来的 iPhone 栏，左上角多一个系统的侧边栏按钮；横屏和 iPad 一样。
- 没解决的：侧边栏盖上来时键盘不收起；系统控件里凡是看尺寸类的（弹出面板的样子、「预览」菜单里的「并排」）都按 iPad 来；
  「<」还是回到标签页里的首页，和侧边栏重复。
- 这条路靠 SwiftUI 让分栏视图认外面改的尺寸类，文档里没写，系统升级后可能失效（未验证）。
- 小屏（iPhone 13 mini，375 点宽，iOS 27.0 模拟器）：平时的做法竖屏、横屏都放得下，横屏顶部一行的按钮也排得开。
  打开实验开关后，竖屏的侧边栏约 320 点宽，只在右边露出约 55 点压暗的内容，几乎就是整页文件树；横屏占一半左右，
  还像个侧边栏。iOS 27 的模拟器还能跑 13 mini、12 mini 和 SE 第三代（真机的支持列表没核对）。

## 需要人在真机上验收的清单

- 地址栏、「<」、「预览」的长按菜单能不能稳定弹出，轻点会不会误触发菜单（模拟器上轻点到生效约有一秒的延迟，原因没查）。
- 文稿页藏掉系统返回按钮之后，从左边缘右滑返回还在不在。
- 键盘弹出时底栏被盖住，切换预览、标签页是否要先收键盘，能不能接受。
- 两种状态切换时没有过渡动画，是直接换掉的，看着是否突兀。
- 文件树很长、展开很多层时，「<」露出文稿位置的滚动准不准。
- iPad：竖屏盖上来的侧边栏，点压暗的地方能不能收起，从左边缘滑出来顺不顺；横竖屏切换时分栏视图会整个重建，
  看有没有闪；拖动标签条；窄窗口时换成 iPhone 布局。
- 纯黑模式下的玻璃和标签条；深色标签条在真机上的层次（模拟器上是照 Safari 取的色）；动态字体放大后地址栏的截短
  （从前面截，保住文档名）。

## 怎么跑

```bash
brew install xcodegen
```

```bash
xcodegen generate
```

```bash
open TabsSpike.xcodeproj
```

在 iPhone 模拟器上先看到只有文件树的样子，点开文稿后是顶部地址栏、底部工具栏和总览网格；
在 iPad 模拟器上是侧边栏文件树、工具栏和工具栏下的标签条。

命令行构建（不用打开 Xcode）：

```bash
xcodebuild -scheme TabsSpike -destination 'generic/platform=iOS Simulator' build
```

## 踩到的坑

- 导航栏中间（`.principal`）的项不会自动套玻璃，`sharedBackgroundVisibility(.visible)` 也不管用，地址栏的胶囊要自己用
  `glassEffect` 套。
- 底栏分成几个 `ToolbarItem`，或放进同一个 `ToolbarItemGroup` 中间加 `Spacer()`，都是每个按钮各自一块玻璃。
  要 Safari 那样的一整条，把按钮放进同一个 `ToolbarItem` 里的 `HStack`；工具栏按理想宽度排这一项，
  `Spacer` 只取最小长度，间距要用 `Spacer(minLength:)` 撑开。
- 工具栏里的 `Label` 默认只显示图标，要显示文字得加 `.labelStyle(.titleAndIcon)`。
- 分栏视图的样式定了就不随方向变：`.prominentDetail` 横屏时侧边栏也收起、盖在内容上；默认样式竖屏时也并排，
  把内容挤窄，地址栏会压到「×」上。Safari 是横屏并排、竖屏盖上。原型按窗口方向换用两个分栏视图（横屏 `.balanced`，
  竖屏 `.prominentDetail`），再按方向设 `columnVisibility`：横屏 `.all`，竖屏 `.detailOnly`。换的时候分栏视图会重建，
  标签页和导航栈都在 `AppModel` 里，不丢。
- 关闭按钮用 `xmark.circle.fill` 加调色板（白叉、`.primary` 圆），深色下 `.primary` 也是白色，叉就看不见了。
  改用单色 `.primary`：叉是镂空的，透出底色，浅色深色都对，Safari 就是这样画的。
- 当前标签页用 `systemBackground` 时，深色下是纯黑，比轨道还暗，像陷下去。改用 `tertiarySystemBackground`：
  浅色是白色，深色比轨道亮一档。
- iPhone 18 Pro 横屏时水平尺寸类仍是紧凑，判断横屏要看垂直尺寸类（`.compact`）。
- 导航栏中间放 SwiftUI 的 `TextField`，用 `FocusState` 设不上焦点，立即设、延迟 150 毫秒再设都不行。
  改用 `UITextField`，在 `didMoveToWindow` 里成为第一响应者再全选。

## 关于「逆向 Safari」

- **调用 Safari 的私有类或接口不可行。** 审核指南 2.5.1 只允许公开接口，私有接口也随时会变。
- **反编译 Safari 来抄实现没有必要，也有许可协议上的问题。**
- **可行的做法是照着行为重做。** 录屏逐帧量尺寸和动画曲线，对照《iPhone 使用手册》里对各布局的描述，
  用公开的集合视图、拖放和 Liquid Glass 接口实现。Safari 的行为拆解见 `docs/safari-tabs.md`。
- **更省事的是读开源浏览器的代码。** 它们已经用公开接口做出了同类界面：

| 项目 | 许可证 | 值得看的部分 |
| --- | --- | --- |
| [Firefox for iOS](https://github.com/mozilla-mobile/firefox-ios) | MPL-2.0 | `firefox-ios/Client/Frontend/Browser/Tabs/Views/` 下的标签页总览（`TabDisplayView.swift`、`TabTrayViewController.swift`） |
| [DuckDuckGo](https://github.com/duckduckgo/apple-browsers) | Apache-2.0 | `iOS/DuckDuckGo/TabSwitcher/TabSwitcherViewController.swift` |
| [Chromium](https://github.com/chromium/chromium) | BSD | `ios/chrome/browser/tab_switcher/ui_bundled/tab_grid/`，同级目录里还有 iPad 的标签条 |

以上三个路径在 2026-12-05 确认存在。MPL-2.0、Apache-2.0、BSD 的代码都可以并入本项目选定的 GPLv3。

调研细节见 `docs/research/apple_platform.md` 第 3 节。
