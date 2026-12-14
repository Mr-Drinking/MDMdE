# 给编码代理的工程约定

## 项目是什么

MDMdE（Mr. Drinking's Markdown Editor，中文区叫「斟酌」）：iOS / iPadOS 27 上的原生 Markdown 写作编辑器，文件夹工作区、Safari 式标签页、GFM 预览、内置 Git（libgit2）。
不做终端。许可证 `GPL-3.0-only`（附 `libgit2` 链接例外），作者署名一律写 Mr. Drinking。范围见 `docs/scope.md`，技术决策见 `docs/decisions.md`，主界面见 `docs/safari-tabs.md`，命名见 `docs/naming.md`。

## 目录约定

- `Packages/`：不依赖 UIKit 的纯逻辑，每个包都能用 `swift test` 在命令行验证。
- `spikes/`：技术实验。每个实验的 README 开头是「要回答的问题」，做完把结论写进 `docs/decisions.md`。
  结论写完的实验就冻结（比如实验 05、07），不再修原型里的问题；正式工程另写，只挑能用的代码搬过去。
- `docs/research/`：调研原始笔记，只读，查事实和来源用。
- `samples/`：测试文档。改了样例要重跑依赖它的测试。
- `scripts/`：构建脚本共用的工具，比如第三方声明的生成器 `third-party-notices.mjs`；npm 包里没带许可证全文的，
  从上游取来放在 `scripts/third-party-licenses/<名称>@<版本>/`。
  TestFlight 的构建状态、测试内容和测试员反馈用 `testflight.mjs` 查看和填写，走 App Store Connect API，密钥放在仓库外（见文件开头）。
  `xcodebuild`、`altool` 都写不了测试内容。

## 常用命令

```bash
cd Packages/MarkdownCore && swift test
```

```bash
cd spikes/02-preview-web && npm install && node build.mjs && node test/verify.mjs
```

```bash
cd spikes/03-language-service && npm install && node build.mjs && node test/bare-vm.test.mjs
```

```bash
cd spikes/01-editor-textkit2 && xcodegen generate && xcodebuild -scheme EditorSpike -destination 'generic/platform=iOS Simulator' build
```

```bash
cd spikes/04-libgit2-build && ./build-libgit2.sh && xcodegen generate && xcodebuild -scheme CloneTest -destination 'generic/platform=iOS Simulator' build
```

```bash
cd spikes/06-device-bench && xcodegen generate && xcodebuild -scheme DeviceBench -destination 'generic/platform=iOS Simulator' build
```

## 规则

1. **逻辑与界面分开。** 能脱离界面的逻辑（解析、格式化、规则判断、编码转换）放进 `Packages/`，必须带单元测试；
   `swift test` 通过才算完成。
2. **界面改动要能构建。** 改完在模拟器上构建通过。涉及输入法、手势、动画、视觉的改动，在说明里列出
   「需要人在真机上验收的清单」，不要自己声称已经验证。
3. **不手改 `.xcodeproj`。** 工程由 `project.yml` 经 XcodeGen 生成，改工程就改 `project.yml`。
4. **只用公开接口。** 不调用私有 API，不依赖系统 App 的内部类。
5. **许可证。** 项目以 `GPL-3.0-only` 发布（`LICENSE`），附 `libgit2` 链接例外（`LINKING-EXCEPTION.md`）与 GPLv3 第 7 条名称/品牌保留（`TRADEMARKS.md`）。
   只引入与 GPLv3 及 App Store 均兼容的依赖，许可证限于这些 SPDX 标识：`MIT`、`ISC`、`BSD-2-Clause`、`BSD-3-Clause`、`Apache-2.0`、`Zlib`、
   `BSL-1.0`、`0BSD`、`Unlicense`、`CC0-1.0`、`PSF-2.0`、不带 Exhibit B 的 `MPL-2.0`；字体另可用 `OFL-1.1` 和 GUST 字体许可证
   （GFL，法律上就是 LPPL 1.3c，声明里记作 `LPPL-1.3c`；2026-12-13 起，只限字体）。双许可的依赖选其中一项，在 ADR-009 写明选了哪项。
   `libgit2` 通过 `LINKING-EXCEPTION.md` 接入；它内含的 xdiff（`LGPL-2.1-or-later`）是唯一的 LGPL 例外，条件见 ADR-009。
   除此以外不引入第三方 GPL、LGPL、EPL 或仅 GPLv2 的代码（不把 bash、git 本体、GNU 工具或第三方 LGPL 库链接进 App）。
   每引入或升级一个依赖，在 `docs/decisions.md` 记一笔，并重新生成第三方声明 `THIRD-PARTY-NOTICES.md`（构建脚本会检查有没有漏）。
   App Store 上架只许官方 App；贡献者按 `CONTRIBUTING.md` 的贡献者条款（第 1.1 版）额外授权维护者，第三方代码不在其内。
   名称、App 图标及其他品牌素材不随 GPL 授权（`TRADEMARKS.md`），不要当成 GPL 代码处理；公开仓库默认不附带图标以保证可自由构建，正式品牌素材与源码隔离。
   正式工程的源文件头按 GPLv3 第 7 条加注 SPDX 标识（`GPL-3.0-only`）及指向 `LINKING-EXCEPTION.md`、`TRADEMARKS.md` 的说明。
6. **文本文件一律 UTF-8、无 BOM、LF。**
7. **最低系统是 iOS / iPadOS 27.2**（ADR-008）。不写向下兼容的分支，27.1、27.2 的接口直接用。用到 iOS 26、27 的新接口时先查官方文档，
   不要凭记忆写：这些接口比多数模型的训练数据新。接口从哪个版本起有、弃没弃用，以本机 SDK（`xcrun --sdk iphoneos --show-sdk-path`）
   的头文件和 `.swiftinterface` 为准：文档网站把「将来弃用」（`API_TO_BE_DEPRECATED`）的接口一律显示成当前版本弃用。
8. **编辑器的四条铁律。**
   - 文本存储里只放纯文本，样式只加在显示层（内容存储代理返回的段落副本）。
   - 不访问 `UITextView.layoutManager`，那会让文本视图悄悄退回 TextKit 1。
   - 开启行号时标题不放大字号，只加粗着色。倍数由 `MarkdownCore.SemanticStyle` 给出，不要在界面层另写一套。
   - 中文不做斜体（ADR-013）。编辑器里不给汉字加倾斜矩阵；预览的样式表保留 `font-synthesis-style: none`。
     看到「汉字没有变斜」不要当成缺陷去修。
9. **与 GitHub 的渲染保持一致。** 加粗、斜体、删除线能否生效以 `MarkdownCore.EmphasisRules` 为准；
   GitHub 不会渲染成粗体的文字，编辑器里也不显示成粗体，格式栏改插 HTML 标签。
   反过来，`<strong>`、`<em>`、`<del>` 这类 GitHub 会渲染的标签，编辑器里也显示出对应的样式，标签本身变淡。
   这条管的是标记是否生效，不管字形：中文不做斜体是有意的差异。
10. **预览与语言服务是 JavaScript。** 改了 `spikes/02-preview-web/src` 要重跑 `node test/verify.mjs`；
    改了 `spikes/03-language-service/src` 要重跑两套测试。
11. **不确定就写下来。** 没验证过的东西标「未验证」，不要写成事实；实验结论和踩到的坑写回对应的 README。
12. **界面文字用简体中文，代码注释用中文，标识符用英文。**界面文字不加中西文、数字之间的手动空格（盘古之白），间距交给系统排版。
13. **优先用系统控件。** 系统更新时它们会自己变好；自绘的只有标签页。没有合适的系统控件时，先问这个功能是不是非做不可。
14. **编辑器的功能按模块组织**（ADR-012）。一个功能一个模块，有明确的建立与拆除时机；文本视图、代理和控制器只做转发，
    模块之间直接调用方法。实验 01 把功能写在一个控制器里，那是原型的写法，不是范例。
15. **不要假设文字只从键盘进来。** 听写、随手写、扫描文本、拖放、粘贴、自动改正、写作工具都会改文本。
    样式和结构的更新挂在文本的变化上，不挂在按键上。
16. **Swift 6 语言模式**（ADR-014）。正式工程和 `Packages/` 用 Swift 6 模式；App 目标打开 Approachable Concurrency，
    默认隔离设为 MainActor；`Packages/` 不设默认隔离，任何线程都能调用。实验保持 Swift 5。

## 已知的坑

- DOMPurify 会删掉值里含 `-->` 的 HTML 属性：Mermaid 源码不能放进属性。
- DOMPurify 也会删掉自定义协议的绝对地址（`<img src="mdpreview://…">` 等）：预览里的图片、音视频用相对路径，靠 `<base>` 解析。
- Mermaid 自带的 `mermaid.min.js` 打包了 Eclipse ELK（EPL），不要直接复制进 `dist/`。预览页从 ESM 入口自己打包并去掉 ELK
  （`spikes/02-preview-web/build.mjs` 的 `noElk`）；升级 Mermaid 后构建报这一步的错，是它注册排版器的写法变了。
- MathJax 4 的字形和扩展按需加载：用 `tex2svgPromise`，同步的 `tex2svg` 遇到没加载的部分会抛出「重试」。新加 TeX 扩展要同时进
  `spikes/02-preview-web/src/mathjax.mjs` 的清单，否则不会打进包、也不放行。MathJax 文件里的字形按原字体的许可证另列（NewCM 是 GFL，
  部分符号取自 AMS msam10，是 OFL）；升级 MathJax 要先核对新版本的字形来源，再改 `scripts/third-party-notices.mjs` 的 `GLYPHS_IN`；
  还要查复制的文件里嵌了哪些别的 npm 包（找别人的版权注释，比如 mhchem 扩展里的 mhchemparser），再改 `EMBEDDED_IN`，不改就构建失败（ADR-009）。
- Swift 调不了 C 的可变参数函数，比如 libgit2 的 `git_libgit2_opts`：要在 C 里包一层不带可变参数的函数。
- 预览页设置 `<base>` 之后，`#锚点` 链接会解析到别处，要由脚本接管。
- App 里预览的滚动位置由 `PreviewWebView.swift` 注入 `.defaultClient` 世界的桥接脚本上报；`spikes/02-preview-web/src/preview.js` 自己的 `scroll` 监听在 App 里不装
  （页面世界拿不到原生的消息处理器，只给演示页用）。改上报逻辑改桥接脚本；两个世界共用 DOM，程序滚动的「不回报」窗口放在 `dataset.ignoreScrollUntil` 上。
- 语言服务用的 Markdown 解析器必须识别 YAML 头，否则它会被当成二级标题。
- Swift 里 `"\r\n"` 是一个 `Character`。处理换行符时按字节或按 Unicode 标量处理，不要按字符。
- 不要往源文件里插入中英文之间的空格。间距是排版层的事：编辑器靠系统，预览页靠样式表里的 `text-autospace`。
- 系统框架的行为看不懂时，在自己的代码里下断点看调用栈里的方法名，或者对框架方法下符号断点。
- `textView(_:shouldChangeTextIn:replacementText:)`、`textView(_:editMenuForTextIn:suggestedActions:)` 和 `UITextView.selectedRange`
  在 iOS 27.2 SDK 里标为将来弃用，用带 `Ranges` 的版本和 `selectedRanges`（iOS 26 起，参数是 `[NSValue]`，可能有多段）。
- 倾斜属性 `obliqueness` 和拉伸属性 `expansion` 在 TextKit 2 下不受支持。
- 文本视图里系统自带的链接点按与长按，触不触发看链接属性放在哪里，与能不能编辑无关（iOS 27.2 模拟器，ADR-008）：
  只加在显示副本上时不触发；加在文本存储上时，正在编辑也是一点就打开链接。苹果文档「只在不可编辑时可交互」的说法不成立。
- 一个段落只认第一个字符上的段落样式：段落样式要加在整段的范围上。
- 内容存储代理（`textContentStorage(_:textParagraphWith:)`）只在段落重新生成时被调用。`textLayoutManager.invalidateLayout(for:)`
  只重新排版，样式会停在旧的状态；要重新套样式，在 `performEditingTransaction` 里对文本存储标记一次属性改动（见实验 01 的 `restyle(_:)`）。
- 重套样式的范围要小，只从改动处往后：让整篇失效，TextKit 2 会重新估算视口外的高度，长文里滚动位置会乱跳。
  判断代码块变了没有要先按改动换算位置再比较，在代码块前面打字只是平移（`MarkdownCore.CodeBlockMap.restyleRange`）。
- 代码与正文要同字号、同一个固定行高，否则段落在代码和正文之间切换时行高变化，下面的内容会挪。行高倍数（`lineHeightMultiple`）
  乘的是每行自己的自然高度，等宽字体的行比含汉字的正文行矮，不能用它。
- 带文字样式的正文字体（`preferredFont(forTextStyle: .body)`）自带约 1.72 点行距，TextKit 2 会把它叠在固定行高之上。
  要每行一样高，排版用同字号、不带文字样式的系统字体（见实验 01 的 `MarkdownStyler`）。
- UITextView 自己就是 `NSTextLayoutManager` 的代理（UIKit 内部类），不要覆盖。要自定义排版片段（比如画圆角底色），
  插一层转发，只在 UIKit 给的是普通 `NSTextLayoutFragment` 时才替换（见实验 01 的 `LayoutFragmentProvider`）。
- iOS 27 起 `UITextView` 遵从视口布局控制器的代理协议，子类可以覆盖那几个方法（ADR-008），但一律要调 super：
  头文件标了 `NS_REQUIRES_SUPER`。
- 中文和西文混排的表格，只有在中文恰为两个西文字宽的等宽字体下才看得出对齐。
- `NSTextTable` 在 iOS 27 开放给了 UIKit，但不要放进编辑器：macOS 的 `NSTextView` 遇到它会退回 TextKit 1，
  `UITextView` 会不会同样退回未验证。
- iOS 27.1 起 `UIView` 的默认布局边距是 0（27.2 发布说明）。视图控制器的根视图仍有系统给的最小边距，
  子视图要沿用就设 `preservesSuperviewLayoutMargins = true`。
- 不要按设备类型（`userInterfaceIdiom`）、屏幕方向或 `UIScreen.main` 决定布局，看尺寸类和视图实际的宽高：iOS 27 上
  iPhone App 在 iPhone Duo 展开后、iPhone 镜像里都会被任意改尺寸（`docs/safari-tabs.md`「iPhone Duo」一节）。
- 用 `drawHierarchy` 截滚动视图，会把系统的顶部边缘虚化一起截进去。要干净的图就裁掉顶栏后面那一截（虚化画在那里；
  渐隐会不会越过这一截未在真机验证），不要临时藏起虚化再 `afterScreenUpdates: true`：那样每次都要同步渲染一帧，
  屏幕上的虚化还会闪一下（`TabContentSnapshotter`）。
- SwiftUI 的 `reorderContainer(for: Item.self)` 按元素类型认条目：`.reorderable()` 所在的 `ForEach` 要直接遍历 `[Item]`。
  iOS 27.2 模拟器上，`LazyVGrid` 从前往后拖，松手时卡片会短暂消失，去掉 `.contextMenu` 也一样。
  总览用非懒加载的 `TabOverviewGridLayout` 保留长按菜单和系统重排。`.contextMenuPreview` 要包含名称，`.dragPreview` 只包含圆角缩略图。
  宽屏标签栏仍用 UIKit 的 `UICollectionView` 和可交互玻璃（见 `docs/decisions.md`）。
- `.navigationTransition(.zoom)` 的起点只能在呈现方：被呈现的一层只能从起点视图里长出来、缩回起点视图。要「页面缩进卡片、卡片放大成页面」
  这种两头都对得上的效果，自己动截图：不带系统动画弹出透明的全屏层，在里面把截图从整页的位置挪到卡片的位置（`TabOverviewHost`）。
- iOS 27.0 弃用、不要再用：`canOpenURL(_:)`（直接打开，再处理失败）、`BGTaskScheduler.submit(_:)`（改用 `submitTaskRequest(_:)`，
  不要在主线程调用）、`UIScreen` 的 `displayLink(withTarget:selector:)`（改用 `UIWindowScene` 的）。
- 常驻 sheet 的内容比当前档位高时，SwiftUI 会把整块内容居中，顶部的按钮被挤到 sheet 可见区域外面
  （`.frame(maxHeight: .infinity, alignment: .top)` 拦不住：子视图比提议的高时，框跟着变高）。要把内容钉在顶上，用 `GeometryReader` 包一层，
  多出来的部分往下溢出、被 sheet 裁掉（0.1.4（5）的常驻文件面板这样做过；0.1.5起按钮改用 `safeAreaBar` 放在面板底部，不再需要）。
- 收在小档位的 sheet 被系统缩成一块浮动的玻璃，里面再套一层胶囊时两层圆角不同心，看着对不齐：要么不套（常驻文件面板收起时用 `Glass.identity`），
  要么用 `ConcentricRectangle` 让里层的圆角跟着容器走。
- 常驻文件面板收在最低一档时，从底栏按钮打开菜单（点「更多」），系统把整块面板当成菜单的来源玻璃：面板被吸进菜单，关菜单时从中间长回来。
  停稳后约 0.7 秒，系统把过渡用的临时玻璃换回面板自己的玻璃（机制是推断），没有动画，玻璃里的虚影和边缘高光会跳一下，深色下明显（作者指出，iOS 27.2 模拟器录屏）。
  这是系统行为：这段时间面板的 SwiftUI 视图不重算，高度、圆角都不变；收起时不画控制栏那层透明度为 0 的玻璃也一样。
  中等高度时菜单从「…」那一小块玻璃长出来，没有这一跳；进出标签页总览也没有。其他按钮长按出的菜单、真机上的表现未验证。
- `.contextMenu` 挂在 `glassEffect` 里面时，菜单预览只有里面的内容，没有玻璃。贴着屏幕顶边的预览会被系统往下挪出边距，
  玻璃留在原地，内容就和玻璃分开了（地址栏：iPhone 竖屏约 16pt，iPad 全屏约 22pt，iOS 27.2 模拟器）。菜单要挂在玻璃外面。
  这时玻璃里如果包着 UIKit 输入框，点它没反应，所以输入框要叠在玻璃上面的一层，不放进菜单范围（`AddressCapsule`）。
- 导航栈里的内容不想给主屏指示条留底部安全区时，`.ignoresSafeArea(.container, edges: .bottom)` 要挂在导航栈里面（`safeAreaBar` 之后）：
  挂在 `NavigationStack` 外面不起作用，导航栈照样把安全区传给里面（iOS 27.2 模拟器实测）。
- 导航栏的大标题（含 `.inlineLarge`）只能在导航栏边距处，挪不动：放进 `ToolbarItem(placement: .title)` 会被居中、系统还另起一行画大标题；
  留着标题再 `.toolbar(removing: .title)` 去不掉，`.topBarLeading` 的项反被挤到右边。要对齐别的东西，就不设系统标题，
  在 `.topBarLeading` 放自己的字（`.sharedBackgroundVisibility(.hidden)`，字要 `.fixedSize()`，否则只给约 36pt 宽、被裁掉）。
- 在 sheet 里给列表加底部的 `safeAreaBar`，要挂在 `NavigationStack` 里面的列表上。挂在导航栈外面时，列表留的底部空白不够，
  滚到底最后一行仍压在栏下面（iOS 27.2 模拟器实测，`WorkspaceShell.PersistentFileSheet`）。
- 按钮里的 `.foregroundStyle(.primary)` 是相对当前前景样式的层级，在列表行按钮里等于强调色，文字会变蓝；要黑字用 `Color.primary`。
- 接着实体键盘时，iOS 27.2 把键盘「最小化」，屏幕上只剩输入附件（格式条），系统**不发任何键盘位置通知**（`keyboardWillShow`、`WillChangeFrame`、`DidHide` 都没有）。
  要知道接没接键盘用 `GCKeyboard.coalesced`（App 刚启动时可能还没发现键盘，开始编辑时再查一次）；要等格式条退下，看它的 `didMoveToWindow`（`FormatBarModule`、`WorkspaceShell`）。
  模拟器默认接着实体键盘，测屏幕键盘要先在 Device Hub 打开软键盘。
- 常驻 sheet 里在拖动过程中切换导航栏的显隐（`.toolbar(.hidden/.visible, for: .navigationBar)`），列表和底部控制栏会跳，工具栏按钮的玻璃也会一下子冒出来。
  要跟着面板高度渐显的标题栏，导航栏一直显示，整块 `NavigationStack` 调透明度（0.1.9 的常驻文件面板）。这时底部的控制栏不能是列表的 `safeAreaBar`：
  最低一档里导航栏仍占着顶上的安全区，剩下的地方放不下控制栏，系统把它往下挤。控制栏叠在导航栈外面（`WorkspaceShell.PersistentFileSheet`）。
- `safeAreaBar` 里只放 `Color.clear`、或者改用 `safeAreaPadding` 留白时，系统不画边缘虚化，栏下面的列表露出清楚的字。要虚化又不想让栏里的东西显示，
  放一份同样的内容再 `.opacity(0)`（iOS 27.2 模拟器对比）。
- 往下滚时整条导航栏收起、反向滚就恢复（「查找」的效果），用 iOS 27 的 `toolbarMinimizationBehavior(.onScrollDown, for: .navigationBar)`，sheet 里也能用。
- 读 sheet 此刻的圆角：放一块铺满 sheet、`cornerConfiguration` 设成 `.containerConcentric()` 的 UIView，在 `layoutSubviews` 里读 `effectiveRadius(corner:)`
  （`ContainerCornerRadiusReader`）。这块视图要 `.ignoresSafeArea()`，否则比 sheet 矮一截（底部主屏指示条那 34pt），读数偏小。
  读出来的是布局坐标：常驻 sheet 收起、浮在中等高度时系统把整块内容缩小显示。`containerCornerOffset(_:sizeToFit:)` 对 sheet 里的底栏没有作用。
- `GeometryReader` 量到的宽度是去掉左右安全区后的那一段；里面的视图忽略左右安全区铺满时，实际宽度是 `leading + width + trailing`。
  iPad 的边栏浮在正文上面，它的宽度算在左边的安全区里：按量到的宽度排并排视图，编辑区几乎全在边栏底下（`DocumentTabView.contentBody`）。
- 常驻的 `EditorViewController` 换容器（转屏、宽窄切换、进出并排）时新旧两棵视图树会短暂并存，旧容器的 update 晚到会把编辑器抢回去，
  随后旧容器拆除时编辑器被一起摘掉，正文整块空白（深色下全黑；机制是推断，按它改后复现用例通过）。只让最新认领的容器挂编辑器，拆除时交还给剩下的最新容器
  （`EditorContainerController.claim(_:)`、`releaseClaim()`）。这个问题浅色、接硬件键盘时复现不出来，要用深色加软键盘试。
- 不打开 `allowsEditingTextAttributes` 的 `UITextView` 只在剪贴板有文字或网址时给「粘贴」：从「照片」拷贝、截屏「拷贝并删除」的剪贴板只有图片，
  编辑菜单、⌘V、键盘上的粘贴按钮都不可用，设了 `pasteConfiguration` 也一样。要在 `canPerformAction` 里按 `UIPasteboard.hasImages` 放行
  （只看类型，不弹粘贴提示；`EditorTextView.acceptsImageOnlyPaste`）。
- iPad 键盘快捷栏（键盘上方那一排）的「粘贴」按钮交来的内容，App 读不出图片和文件：`NSItemProvider` 和同步读 `UIPasteboard` 都报未授权
  （PBErrorDomain 13，iOS 27.2 模拟器）；长按菜单里的「粘贴」和 ⌘V 可以。读不出来时提示改用这两种（`ClipboardModule`）。
- 「文件」里拷贝或拖来的文件，除了 `public.file-url` 还登记一个 `public.url`：判断是不是网址要先排除带文件地址的，否则交给系统默认处理，
  插进来的是一长串本机 `file://` 路径。
- iOS 26 起 `UIDocument` 存只读的原件时（锁定的文件实测；只读权限的未验证），会由系统服务把原件「导入」App 的 Documents 根目录、改存那一份
  （系统日志「document is readonly and will be imported now」，`UIDocument.didMoveToWritableLocationNotification`），改动从此不进原件。
  定时自动保存走的是内部路径，不经过 `save(to:for:)`：两处都要拦（`MarkdownDocument.isReadOnlyOriginal`）。
- iPhone 竖屏的常驻文件面板随键盘显隐，弹窗挂在当前可见的那一层。新加的弹窗、以及「马上就要弹窗」的等待状态，都要算进 `hasAnyModalPresented`，
  把面板钉住：否则收键盘时面板正往上弹，弹框挂到半路的面板上弹不出来，面板也跟着不见（0.2.3 验收 4.6，「改动存不进」漏了这一项）。
- iOS 27.2 TextKit 2 `UITextView` 在改完左右 `textContainerInset`（布局失效）且视口尚未重排时，若紧接着单改底边距或调用 `setContentOffset`，
  随后再改 `frame` 宽度和左右边距，末段坐标会被缓存到 `y = 0`，`ui_contentSizeForLastContainerView` 从此只返回末段高度导致滚不动（纯原生 `UITextView` 模拟器实测）。
  不要在 `updateUIViewController` 或键盘通知里趁旧 `bounds` 同步改 `textContainerInset`，统一标 `setNeedsLayout()` 交由 `viewDidLayoutSubviews` 在最终 `bounds` 下一次性应用，
  且 `contentInset.top` / `setContentOffset` 写在 `textContainerInset` 之前（`EditorViewController`）。
  排好顺序躲不全：宽度先变、边距后到也会卡死（那一轮 UIKit 按旧边距算容器宽度，956pt 转 440pt 带 320pt 边栏只剩 26pt 宽）；
  iPad 横屏并排时分隔条动画只改宽度、不改边距，也时有时无地卡死（内容高度从约 3600pt 掉到 204pt），哪次卡跟布局时机有关，
  改动一处无关的约束更新都会让它从不出现变成三四次出一次；长文先在零宽度下写入、接上窗口后再排版，内容高度卡在 180pt。
  所以 `viewDidLayoutSubviews` 在宽度或左右边距变过之后查一次：末段不是首段、坐标却是 0，就让整篇 `invalidateLayout(for: documentRange)` 再排版
  （`EditorViewController.repairCollapsedLayoutIfNeeded`，10万字长文上检查约 0.06ms）。只让末段或视口重新排版、`layoutViewport()` 都救不回来。
  TextKit 2 的 `UITextView` 不认 `textContainer.widthTracksTextView = false`：设了以后改视图宽度，容器照样按「视图宽度减当前边距」变（iOS 27.2 模拟器日志）。
- 转屏换容器之后，`keyboardWillChangeFrame` 有时只报格式条那 60pt，主键盘那一块只在 `keyboardDidChangeFrame` 里出现一次，随后又被只报格式条的通知盖掉
  （iOS 27.2 模拟器，软键盘）；按通知算遮挡，转屏后文末会压在键盘下面。
  遮挡高度直接取 `view.keyboardLayoutGuide.layoutFrame` 与 `view.bounds` 的交集；只读这个值的话，格式条单独变高时没有布局回调，
  要放一块钉在键盘布局指南上沿的隐藏零尺寸视图，让它触发 `viewDidLayoutSubviews`（`EditorViewController.keyboardGuideTracker`）。
- SwiftUI 的 `ShareLink` 放进 `.contextMenu` 里的 `ControlGroup` 时点击没有任何反应（iOS 27.2 iPhone 与 iPad 模拟器均复现）。
  文件面板与地址栏的共享改用普通 `Button` 调 `WindowModel.shareFileTreeItem(_:)`（先落盘再由 `ShareSheetPresenter` 呈现 `UIActivityViewController`，并算进 `hasAnyModalPresented` 钉住窄屏常驻面板）。
- 窄屏 `List(.sidebar)` 里嵌套 `DisclosureGroup` 时，每行底部分隔线默认对齐该行自己的文字左缘，子目录末项下方接较浅层级行时细线会缩在右边错位；
  按相邻两行里较浅的层级通过 `.alignmentGuide(.listRowSeparatorLeading)` 向左回退对应级数（每级 20pt，规则见 `MarkdownCore.FileTreeSeparatorRules`）。
- 跨转屏保留状态的二级弹窗（`ActiveSheet`：设置、大纲、统计、移动目标选择）不能重复挂在随宽窄屏显隐的 `PersistentFileSheet` 里：
  否则 iPhone 竖屏转横屏时 `PersistentFileSheet` 卸载会连带关掉二级弹窗再由主视图重建（导航栈丢失）。统一只挂在主视图 `ZStack` 上（`ActiveSheetPresenter`），
  从窄屏弹出前先收起 `PersistentFileSheet` 并在 `onDismiss` 经 `pendingActiveSheet` 呈现（`WorkspaceShell`、`AppModel`）。
- SwiftUI 用 `.blendMode(.destinationOut)` + `.compositingGroup()` 做的镂空角标图标放进 iPad `NavigationSplitView` 液态玻璃侧边栏时，
  侧边栏 vibrancy 会把镂空缝隙糊淡；在 `.foregroundStyle` 之后加留白包裹的 `.padding(6).drawingGroup().padding(-6)` 先离屏栅格化再交给侧边栏着色即可保持锐利（`ICloudFolderIcon`）。
