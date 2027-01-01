# 给编码代理的工程约定

## 项目是什么

MDMdE（Mr. Drinking's Markdown Editor，中文区叫「斟酌」）：iOS / iPadOS 27 上的原生 Markdown 写作编辑器，文件夹工作区、Safari 式标签页、GFM 预览、内置 Git（libgit2）。
不做终端。许可证 `GPL-3.0-only`（附 `libgit2` 链接例外），作者署名一律写 Mr. Drinking。范围见 `docs/scope.md`，技术决策见 `docs/decisions.md`，主界面见 `docs/safari-tabs.md`，命名见 `docs/naming.md`。
知道、但没修的问题只记在 `docs/known-issues.md`，修掉就从那里删，别的文档不另记。

## 目录约定

- `Packages/`：不依赖 UIKit 的纯逻辑，每个包都能用 `swift test` 在命令行验证。
- `Web/Preview/`是正式预览前端。源码、锁文件、构建脚本、`dist/`和同级的`THIRD-PARTY-NOTICES.md`一起提交。
- `spikes/`：技术实验。每个实验的 README 开头是「要回答的问题」，做完把结论写进对应的 ADR（`docs/decisions/`，目录在 `docs/decisions.md`）。
  结论写完的实验就冻结（比如实验 05、07），不再修原型里的问题；正式工程另写，只挑能用的代码搬过去。
- `docs/research/`：调研原始笔记，只读，查事实和来源用。
- `samples/`：测试文档。改了样例要重跑依赖它的测试。
- `scripts/`：构建脚本共用的工具，比如第三方声明的生成器 `third-party-notices.mjs`；npm 包里没带许可证全文的，
  从上游取来放在 `scripts/third-party-licenses/<名称>@<版本>/`。
  TestFlight 的构建状态、测试内容和测试员反馈用 `testflight.mjs` 查看和填写，走 App Store Connect API，密钥放在仓库外（见文件开头）。
  `xcodebuild`、`altool` 都写不了测试内容。

## 常用命令

```bash
./scripts/test-core.sh quick
```

```bash
xcodegen generate && xcodebuild -scheme MDMdE -destination 'generic/platform=iOS Simulator' build
```

```bash
node --test scripts/cla.test.mjs scripts/third-party-notices.test.mjs && node scripts/third-party-notices.mjs --check
```

模拟器只跑和改动有关的测试，选法见[测试与验收](docs/testing.md)。发TestFlight前不另外加跑。

核对现有预览产物（首次安装WebKit和更新产物见[预览前端](Web/Preview/README.md#构建与验证)）。

```bash
(cd Web/Preview && npm ci && node build.mjs --check && npm test)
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
   平时跑上面的快速档，涉及数据安全、共用测试工具或跨模块的改动还要跑`./scripts/test-core.sh full`。
2. **界面改动要能构建。** 改完在模拟器上构建通过。涉及输入法、手势、动画、视觉的改动，在说明里列出
   「需要人在真机上验收的清单」，不要自己声称已经验证。
3. **不手改 `.xcodeproj`。** 工程由 `project.yml` 经 XcodeGen 生成，改工程就改 `project.yml`。
4. **只用公开接口。** 不调用私有 API，不依赖系统 App 的内部类。
5. **许可证。** 项目以 `GPL-3.0-only` 发布（`LICENSE`），附 `libgit2` 链接例外（`LINKING-EXCEPTION.md`）与 GPLv3 第 7 条名称/品牌保留（`TRADEMARKS.md`）。
   只引入与 GPLv3 及 App Store 均兼容的依赖，许可证限于这些 SPDX 标识：`MIT`、`ISC`、`BSD-2-Clause`、`BSD-3-Clause`、`Apache-2.0`、`Zlib`、
   `BSL-1.0`、`0BSD`、`Unlicense`、`CC0-1.0`、`PSF-2.0`、不带 Exhibit B 的 `MPL-2.0`；字体另可用 `OFL-1.1` 和 GUST 字体许可证
   （GFL，法律上就是 LPPL 1.3c，声明里记作 `LPPL-1.3c`；只限字体）。双许可的依赖选其中一项，在 ADR-009 写明选了哪项。
   `libgit2` 通过 `LINKING-EXCEPTION.md` 接入；它内含的 xdiff（`LGPL-2.1-or-later`）是唯一的 LGPL 例外，条件见 ADR-009。
   除此以外不引入第三方 GPL、LGPL、EPL 或仅 GPLv2 的代码（不把 bash、git 本体、GNU 工具或第三方 LGPL 库链接进 App）。
   每引入或升级一个依赖，在 ADR-009（`docs/decisions/009-license/dependencies.md`）记一笔，并重新生成第三方声明 `THIRD-PARTY-NOTICES.md`（构建脚本会检查有没有漏）。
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
9. **与 GitHub 的渲染保持一致。** 加粗、斜体、删除线能否生效，`www.` 开头的是不是网址，照 GitHub 的实际判定，不照 CommonMark 新版：¥、℃ 这类符号不算标点，单个的 `~` 也是删除线。
   编辑器用 `MarkdownCore` 的 `EmphasisRules`、`InlineParser`，预览用 `Web/Preview/src/` 的 `emphasis.mjs`、`bare-links.mjs`，改一边就改另一边；
   两边的测试都拿 `scripts/gen-github-fixtures.mjs` 向 GitHub 取回的结果核对，预期不从自己的实现或 markdown-it 推。
   GitHub 不会渲染成粗体的文字，编辑器里也不显示成粗体，格式栏改插 HTML 标签；格式栏还要求在 CommonMark 0.31 下也生效，插出来的放到别的 Markdown 软件里也认。
   反过来，`<strong>`、`<em>`、`<del>` 这类 GitHub 会渲染的标签，编辑器里也显示出对应的样式，标签本身变淡。
   这条管的是标记是否生效，不管字形：中文不做斜体是有意的差异。
10. **预览与语言服务是 JavaScript。** 审计预览时保留原产物，先运行`--check`。先覆盖再比对会漏掉过期或漏提交的文件。
    改了`Web/Preview/`的源码、页面或构建脚本，重新生成产物后跑上面的核对和测试。升级了markdown-it，或者改了公式、YAML头、别的块的认法，编辑区的`MarkdownCore.BlockParser`跟着改，改到`BlockParityTests`通过（ADR-002「结构层」）。改了`spikes/03-language-service/src`要重跑两套测试。
    改了共享声明生成器，还要跑声明脚本测试，并重新构建预览页和语言服务，核对两份声明。
    语言服务没有`--check`，构建直接覆盖已提交的`dist/`：在没有未提交更改的工作树里构建，再用`git diff --exit-code`比对。
11. **不确定就写下来。** 没验证过的东西标「未验证」，不要写成事实；实验结论和踩到的坑写回对应的 README。
12. **界面文字用简体中文，代码注释用中文，标识符用英文。**界面文字不加中西文、数字之间的手动空格（盘古之白），间距交给系统排版。
    口吻照系统 App：句子短，说「无法」「不可用」，说「更改」不说「改动」（ADR-007「界面用词」）。
13. **优先用系统控件。** 系统更新时它们会自己变好；自绘的只有标签页和顶栏（ADR-006）。没有合适的系统控件时，先问这个功能是不是非做不可。
14. **编辑器的功能按模块组织**（ADR-012）。一个功能一个模块，有明确的建立与拆除时机；文本视图、代理和控制器只做转发，
    模块之间直接调用方法。实验 01 把功能写在一个控制器里，那是原型的写法，不是范例。
15. **不要假设文字只从键盘进来。** 听写、随手写、扫描文本、拖放、粘贴、自动改正、写作工具都会改文本。
    样式和结构的更新挂在文本的变化上，不挂在按键上。
16. **Swift 6 语言模式**（ADR-014）。正式工程和 `Packages/` 用 Swift 6 模式；App 目标打开 Approachable Concurrency，
    默认隔离设为 MainActor；`Packages/` 不设默认隔离，纯逻辑任何线程都能调用，要在主线程的类型（文稿会话、会话池）
    显式标 `@MainActor`。实验保持 Swift 5。
17. **发布标签用附注标签，与 TestFlight 说明、GitHub Release 同步。** 打版本 tag（如 `v0.3.4-39`）一律用附注标签
    （`git tag -a --cleanup=verbatim`），不用轻量标签；标签说明首行为版本摘要（如 `0.3.4（39）：发布 TestFlight`），
    空一行后同步写入该构建在 `scripts/testflight.mjs` 中对应的 `zh-Hans` 测试内容（加 `--cleanup=verbatim`
    防止 `# 更新说明` 等行被 `git tag` 当作注释删掉），再推送到远端。
    说明以 `# 更新说明` 开头，小节用 H3，小节里再分用 H4，不用 H2。
    标签那份在中西文、数字之间加盘古之白，除空格外和 TestFlight 那份一字不差；TestFlight 那份不加。
    标签推上去以后，在同一个标签上建 GitHub Release（`gh release create <标签> --verify-tag`）：标题只写版本号和构建号
    （如 `0.3.4（39）`），正文是标签说明去掉首行，不附安装包。
    作者在 App Store Connect 里手改过的，以改过的为准，标签和 Release 跟着改。
18. **文档只写现在有效的规则。** 改决定就改原文，被取代的当场删掉，不追加带日期的「补」；为什么改、改了哪些代码、
    怎么验证的写进提交说明，历史靠 `git log -p`，不另建归档。同一个决定只存一处。一个文件要能一次读完（约一万五千字以内），
    超过就按主题拆。写法见 `docs/decisions.md` 开头。
19. **修审计问题连同类一起修，测试按用途定预期。** 修一处问题时搜同类调用点，包括文档和脚本里的命令。
    同类调用点按写入点找：同一份数据从几个入口写（工具栏和长按菜单的导入、普通保存和冲突写入），每个入口都要守住。
    同一件事有几处在判断（比如原件变没变：读盘比对、写入核对、重启恢复），口径要一致，改一处就核对其余几处。
    改了函数在某种状态下的返回值，查遍调用方。
    同一块逻辑第二次出同类问题，先停下来换设计，不再加标记、等待或豁免；要改已定的规则就先问作者。
    几个信号先后不定时，不要配对去重，每次都去读那个能直接读到的事实。
    回归测试从使用方的要求推导预期，比如与仓库里已提交的产物比对，不能只让同一套实现生成两次再互比。
    加拦截的修复同时测放行方向：条件恢复以后照常能走通，否则「一直拦着」也能通过全部测试。
    可能丢字、写错位置、越权、串号的改动，并发时序和严重回归，逐个独立的失败场景反向核对：
    用修前版本或注入对应故障，确认用例因预期原因失败，修后再过。按钮会删文件，也按这一档。
    普通缺陷复现一次即可；新功能按可观察的行为验收，输入值的变体合成表，不逐项改坏源码。
    规则组合在包里测，模拟器测系统接线。新增截图、逐帧检查前先确认普通断言看不出问题。
    随机序列里操作的先后也要随机，不能按实现预想的次序给。
    改了测试共用的操作，重跑用到它的全部用例，核对实际执行的结果。
    读写用户数据的改动，开工前先按[数据安全](docs/decisions/007-workspace/data-safety.md)写失败情况表，写进提交说明。
20. **排队等待不等于正在执行。** 在队列里等着的请求，可以算进界面上的进度，但能不能开始别的操作只看正在执行的。
    能取消的等待，取消时要立刻出队。几个请求合并时只共享对每一个都成立的结果（比如失败），成功后各自再复核。
    全局流程（重扫、状态处理）只把请求排进各自的队列，不等它们轮到：一条队列卡住，不能拖住全部。
    会话队列的具体规则见 ADR-007「代码约定」。
21. **别的代理的结论只当线索。** 审计结论、修法和交接说明先自己复现，再决定怎么改；不同意就写明理由，接着做。
    作者的决定、ADR 和本文件的规则照旧要守。

## 已知的坑

框架和工具的坑按区域分篇记在 `docs/pitfalls/`（目录在 `docs/pitfalls.md`）。改到下面这些地方之前，先读对应的一篇；踩到新坑也写进那里。

| 要改的地方 | 读哪篇 |
| --- | --- |
| 预览页、Mermaid、MathJax、DOMPurify、语言服务 | [预览与语言服务](docs/pitfalls/preview-and-language-service.md) |
| 编辑器的样式、行高、链接、排版、`textContainerInset`、换容器 | [编辑器排版](docs/pitfalls/editor-layout.md) |
| 键盘显隐与遮挡、格式条、实体键盘 | [键盘](docs/pitfalls/keyboard.md) |
| 粘贴、拖放、`UIDocument`、只读文件 | [剪贴板、拖放与文件](docs/pitfalls/clipboard-drag-and-files.md) |
| 布局边距、安全区、`GeometryReader`、iPad 边栏 | [布局与尺寸](docs/pitfalls/layout-and-sizing.md) |
| 标签页总览、截图、缩放过渡、拖动重排 | [标签页与总览](docs/pitfalls/tabs-and-overview.md) |
| sheet、常驻文件面板、弹窗 | [sheet 与常驻文件面板](docs/pitfalls/sheets-and-file-panel.md) |
| 导航栏、列表、`contextMenu`、液态玻璃、图标 | [导航栏、列表、菜单与玻璃](docs/pitfalls/navigation-lists-menus-glass.md) |
| libgit2 等 C 接口、把文件位置存下来、看不懂的系统行为 | [Swift 与系统接口](docs/pitfalls/swift-and-system-apis.md) |

改哪里都会碰到的几条：

- 会话和会话池的规则在 `Packages/MarkdownCore/Sources/MarkdownCore/Sessions/`。时序用例写在包里的 `SessionTimingTests`，
  用 `Support/` 下的内存文件系统和假时钟控制先后，系统接线另跑模拟器模型测试（ADR-007「代码约定」）。
- App模型测试的等待、临时目录和偏好、两个窗口的环境、卡住东西的时限，都用`App/Tests/TestSupport.swift`里共用的，外部文件夹的环境在`FolderAccessLedger.swift`。
  不在新文件里另写，也不新建`UserDefaults(suiteName:)`，原因见那里的注释。等条件成立再核对，不靠固定睡多久。
- 模拟器测试用独立包标识。日常用`Models`，涉及真实窗口、预览或剪贴板时加跑`Interaction`里的相关用例。
  新增或改名时核对[测试分组](docs/testing.md#模型测试)，别手写跳过名单。
- `xcodebuild test-without-building -xctestrun …`要带`-derivedDataPath`，用`build-for-testing`那一步的同一个目录。
  不带的话每跑一次就在`~/Library/Developer/Xcode/DerivedData`里新建一个目录，只带`-resultBundlePath`也一样。
- 同一会话保存、另存、重载、冲突处理和关闭共用`SessionOperationQueue`，操作内部不排队等自己（规则20）。原件写协调区内核对指纹。排队不能替代对编辑版本、页面、引用和外部变化的复核。
- 已打开的文稿按 `SessionID` 识别。标签页取会话时带上 `tabID`，补救、冲突和移动回调按原会话核对。
  外部移动在呈现者换址前永久锁写，主线程解绑路径，核对期间保留原标签页绑定。旧稿预览、另存取`originalURL`，不要用已经换址的`fileURL`。
  文件变化走`FileChangeChannel`，路径身份用`MarkdownCore.PathIdentity`。应用内移动先关稿，不能凭近期用过的路径跳过呈现者通知（ADR-007）。
- 后台协调着读写磁盘用`MarkdownCore.FileCoordination`，不直接调`NSFileCoordinator`的同步写法；会话的写入标`cancellable: false`。往用户的文件夹里放新项目用`MarkdownCore.UnfinishedItem`，放齐了才有正式名字。用户发起的文件操作经`WindowModel.run`登记，列表里看得到进度、能取消（ADR-007「进度和取消」）。
  文件索引按本机、iCloud、每个外部文件夹分份，各扫各的，改完磁盘只等改到的那几份（`rescan(touching:)`）；启动不等外部文件夹。索引里查不到不等于没有了：要等的、要清理的先问那一份的阶段（`WorkspaceStore.stage(of:)`），不自己拿标志去拼（ADR-007「各份数据齐不齐」）。
  挂载、卸载外部文件夹只动目标那一行，能用的行访问不能停下又重新开始；列表、索引、名字表同一刻换。编号变了只有两行并成一行（`ExternalFolderChanges`），记录都改好了，挂载表才存盘（ADR-007「文件索引与外部文件夹的挂载」）。
- 关页和注销窗口只释放引用。有改动的会话只有保存成功、同版本另存成功或用户明确放弃才能离池。备份成功也要保留原会话。
  有删除、同名替换或新建云端默认文件夹的提问时，按钮捕获当次请求，操作前复核目标身份或连接代次。
- 提示框、文件选择器、快速查看一律经`WindowModel.ask`排队，由`DialogPresenter`在自己的窗口里弹，不用SwiftUI的`.alert`、`.confirmationDialog`、`.fileImporter`、`.quickLookPreview`；
  后台出的错不弹框，经`SharedAppStore.report`进横幅（ADR-007「弹窗和横幅」）。
- iCloud异常（未登录、系统关云盘、换号、账号标识读不出、容器不可用）时同步整块冻结。冻没冻只记一份，在`WorkspaceStore.iCloudFreeze`（`MarkdownCore.ICloudFreezeMachine`），会话池、界面都来读，不另存。
  在第一次`await`之前永久锁死旧`UIDocument`、解绑路径、保留所有iCloud页只读、撤下「斟酌笔记」询问并改由`WorkspaceStore.frozenICloudTree`灰显文件树；恢复后不自动解冻，等用户点「重新载入」统一换用全新`UIDocument`按「本地备份与恢复」核对（ADR-007「iCloud整块冻结与恢复」）。
  换号只看读到的账号，通知只是提醒去核对，不配对、不等待。冻结代次和`iCloudImportFence`要等通知到了才推进，身份可能先变：iCloud里每个写入点在写之前另外核对实时身份（`ICloudAccountCheck`）。
  文件操作凭点按那一刻签的许可（`ICloudImportPermit`），一路传到写盘；没带的入口直接拒绝，不补签。许可只在入口、写盘、打开前看，中间要等的步骤用`whilePermitted`包着，别处不再加检查（ADR-007「iCloud的写入许可」）。
- 文稿重载与脏状态统一用 `DocumentSaveSnapshot.sameText` 按 UTF-8 字节比较。个人收藏存成条目（位置、是不是文件夹、收藏时间，iCloud 条目另记账号，
  `MarkdownCore.FavoriteEntry`），按收藏时间排；设置与收藏同步每项一个 KVS 键，编排在 `MarkdownCore.PreferencesSyncEngine`，App 只做接线。
  合并前查前提（账号、云端标记、本机读得出），基线只记读回一致的，先删后加、按全部键数核对上限；读不出不当成空（ADR-007「设置与收藏同步」）。
- 文件面板「导入文件…」和系统交来的单文件都走 `WorkspaceStore.receiveIncomingFile`。保留 `LSSupportsOpeningDocumentsInPlace = true`，
  已索引的文稿原地打开，其余导入默认新建位置。手动「另存副本」用 `localCopyDestination`。自动备份用 `SessionBackups`，按会话和实际保存的版本清理，恢复先核对原件、账号和容器代次。详见 ADR-007。
- `textView(_:shouldChangeTextIn:replacementText:)`、`textView(_:editMenuForTextIn:suggestedActions:)` 和 `UITextView.selectedRange`
  在 iOS 27.2 / 27.3 SDK 里标为将来弃用，用带 `Ranges` 的版本和 `selectedRanges`（iOS 26 起，参数是 `[NSValue]`，可能有多段）。
- iOS 27.0 弃用、不要再用：`canOpenURL(_:)`（直接打开，再处理失败）、`BGTaskScheduler.submit(_:)`（改用 `submitTaskRequest(_:)`，
  不要在主线程调用）、`UIScreen` 的 `displayLink(withTarget:selector:)`（改用 `UIWindowScene` 的）。
- Swift 里 `"\r\n"` 是一个 `Character`。处理换行符时按字节或按 Unicode 标量处理，不要按字符。
- 工作区里的路径一律是 `MarkdownCore.WorkspacePath`（在哪一处，加一级一级的名字；外部文件夹的头一级是它在挂载表里的编号，一直不变），不写成 `String`，也不拼成文字再切：名字里可以有冒号。给人看、排先后、拷贝、写进链接的先经名字表换成 `ShownPath`（`WorkspaceStore.shown(_:)`），存盘用 `stored`，两样不能混；`name` 只用在文件和里面的文件夹上，外部文件夹自己的名字也查名字表。编号绝不能显示、写进文稿。
  链接、磁盘地址这类本来就是文字的，切用 `WorkspacePath.components(of:)`，比用 `PathIdentity.isSameOrDescendant`，不用 `split(separator: "/")`、`hasPrefix(文件夹 + "/")`（[Swift 与系统接口](docs/pitfalls/swift-and-system-apis.md)）。
- 不要按设备类型（`userInterfaceIdiom`）、屏幕方向或 `UIScreen.main` 决定布局，看尺寸类和视图实际的宽高：iOS 27 上
  iPhone App 在 iPhone Duo 展开后、iPhone 镜像里都会被任意改尺寸（`docs/safari-tabs.md`「iPhone Duo」一节）。
- 不要往源文件里插入中英文之间的空格。间距是排版层的事：编辑器靠系统，预览页由 `Web/Preview/src/autospace.mjs` 照系统的规则加（ADR-003）。
