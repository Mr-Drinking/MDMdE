# 斟酌 v0.1.9 问题清单

2026-12-10。审查对象：v0.1.9（构建 13），提交 `7840fce`。只读审查，没有改代码。不含顶栏收起（`ScrollChromeModel` 的 Chromium 移植）部分。

## 2026-12-11 修复进展

- 第 1–3 条已修复。iOS 27.2 模拟器的 `MDMdEModelTests` 覆盖了关页前保存、书签恢复、失效书签状态、冲突时保留改动、编辑器保留空行以及磁盘尾换行归一化。书签测试使用模拟器测试进程可访问的文件。
- 第 4 条已接入原始图片数据和系统拖放。模拟器模型测试验证了同一文稿连续存图使用不同路径并保留原字节。图片拖入的手势与文件提供方写入权限待真机验收。
- 第 5 条已将文件操作后的递归扫描和全局替换统计放到后台。启动时恢复标签页仍依赖一次初始扫描。
- 第 6 条已修复分隔线续行并补齐预览测试的 npm 锁文件。审计指出的两个未使用变量在本轮改动前已清除，编译时另发现的标签条旧特征变化回调已换成公开的特征监听接口。

### 真机验收清单

- 从「文件」App单独打开未挂载的文稿，输入后一秒内关闭最后一个标签页。从「最近关闭」、重新启动以及「文件」App分别检查文稿内容和书签权限。也试一次提供方暂时不可用后的重新授权。
- 文末按两次回车，用软键盘切到别的App再回来，检查选区、撤销和空行。分别在本地已保存和未保存时触发iCloud外部更新，检查重载、冲突横幅和确认按钮。
- 从照片或「文件」App粘贴或拖入JPEG、HEIC和GIF，检查原文件格式、动图和插入位置。在同一秒内连续插入两张。单文件权限下应显示打开所在文件夹的提示。
- 挂载包含数千个文件的文件夹，连续创建和改名，随后开始并取消全局替换统计，检查目录索引和交互响应。
- 切换浅色和深色外观，检查已选标签的胶囊边框及底色是否同步更新。

## 怎么审的

- 环境是 Linux，没有 Xcode。能在命令行跑的都跑了：
  - `Packages/MarkdownCore`：Swift 6.4.2 跑 `swift test`，128 个测试全部通过，没有警告。
  - `spikes/02-preview-web`：按 lockfile 重新构建，产物与仓库里的 `dist/` 逐字节相同；`node test/verify.mjs` 在无头 WebKit（Playwright）里全部通过。
  - `spikes/03-language-service`：重新构建，产物逐字节相同；`bare-vm.test.mjs` 开 JIT、`--jitless` 都通过。`jsc-driver.js` 需要 JavaScriptCore，没跑。
  - 按 `AGENTS.md` 的规则逐条检索：没有访问 `layoutManager`，没用将来弃用的 `selectedRange` 和 `shouldChangeTextIn`，没有按 `userInterfaceIdiom` 或 `UIScreen.main` 排版，没有调用私有接口；Swift 源文件都有 SPDX 头；文本文件没有 BOM、CRLF 或非 UTF-8。
- 没跑的：App 的编译、`App/UITests` 的 12 个界面测试、任何模拟器和真机上的行为。
- 可信度：「确认」是实际运行看到的；「代码推断」是读代码得出、还没跑过的。
- 严重度沿用 v0.1.3 审计：P0 崩溃、丢数据；P1 功能失效；P2 体验与规范；P3 细节。
- v0.1.3 审计列的 P0（改名丢字、并排预览闪退、预览安全等）从代码看已经修了，这里不再列。那份报告（`docs/audit-v0.1.3.md`）已经用完，随这份清单一起删掉；原文在提交 `7840fce` 及以前的历史里，ADR 和代码注释里的「审计第几节」指的都是它。法律审计（`docs/audit-legal-v0.1.3.md`）2026-12-10 也删了：只记在它里面的几项挪进了 ADR-009，原文用 `git log -- docs/audit-legal-v0.1.3.md` 找。

---

## 一、正确性问题

### 1.【P0，代码推断】从「文件」App 单独打开的文稿，关标签页会丢掉最后几秒的输入

路径：

1. `MDMdEApp.swift` 的 `handleIncomingFileURL`（`:87–107`）调 `WorkspaceStore.registerExternalSingleFile`（`WorkspaceStore.swift:226`）。这里只调一次 `startAccessingSecurityScopedResource()`，URL 只存在内存里的 `standaloneFileURLs`（`:120`），不存书签。
2. 打字后，`DocumentSession.handleUserTextEdit` 要停笔 2 秒才主动请 `UIDocument` 保存（`DocumentSession.swift:545–553`）。
3. `WindowModel.closeTab`（`AppModel.swift:1549–1554`）：关掉的是单文件、而且别的窗口没开着它时，直接调 `removeStandaloneSingleFile`，当场 `stopAccessingSecurityScopedResource()`（`WorkspaceStore.swift:619–625`）。在这之前没有保存、关闭会话；随后的 `pruneAllUnusedSessions()` 只在不活跃会话超过 6 个时才关会话，所以这个会话通常还留在池里。
4. 授权计数归零后，还没执行的自动保存、以及下次进后台时的 `flushAllSaves` 都写不进去。自动保存失败没有提示：`DocumentSession` 给 `onStateChanged` 的回调只处理 `.inConflict`（`DocumentSession.swift:104–109`）。要等进后台统一保存时才弹「保存失败」，那时标签页已经关了。

对照：移除外部工作区是先 `await sessions.flushAndClose(prefix:)` 再释放授权（`AppModel.swift:1866–1876`），`unmountExternalWorkspace` 的注释也要求调用方先保存并关闭会话（`WorkspaceStore.swift:606`）。单文件这条路漏了。

连带：

- 关掉之后，「重新打开关闭的标签页」找不回这个文件（URL 已经从 `standaloneFileURLs` 里删了）。
- 重启后这类标签页被换成起始页，提示却写「部分上次打开的文稿已移动或删除」（`AppModel.swift:2304–2307`），文件其实没动。

改法：

- `closeTab` 里对单文件先 `await sessions.flushAndClose(prefix: doc)`，存完、关完再释放授权。
- 单文件也存书签，重启后能恢复标签页；书签失效时的提示和「已移动或删除」分开。

验收（需要模拟器或真机）：从「文件」App 用斟酌打开一篇 `.md`，输入几个字后一秒内关掉标签页，再从「文件」App 打开，刚才的输入应该还在。

### 2.【P1，代码推断】编辑过一次以后，任何外部修改都被当成冲突，并暂停保存

路径：

1. `hasUserEdited` 第一次输入就设为 true（`DocumentSession.swift:523`），之后只在打开（`:283`）、「重新载入」（`:465`）、选用冲突版本（`:493`）时归零；保存成功后不归零。
2. `checkExternalModification`（`:444`）和 `handleUIDocumentExternalReload`（`:558`）都用 `hasUserEdited || document.hasUnsavedChanges` 判断「有没有未保存的内容」。
3. 于是：在斟酌里改过、已经存好，之后文件被 iCloud 同步、被别的 App 改了（将来还有 git pull），回到前台就会出现冲突横幅「为免覆盖，暂停了保存」。ADR-007 的约定是有未保存内容时才提示冲突。
4. 冲突期间编辑器仍然可以输入：`updateWriteGateAndEditableState` 只看编码（`:264–269`）。新输入只在内存里，这时 App 被系统回收就丢了。

改法：判断条件换成 `document.hasUnsavedChanges || latestTextSnapshot() != document.lastPersistedText`；`hasUserEdited` 只留给尾空行归一化用（或者按第 3 条一并去掉）。判断写成纯函数放进 `Packages/`，先写出失败的用例（`AGENTS.md` 第 1 条）。

同一处的不对称（P1）：横幅上的「重新载入」（`resolveConflictByReloadingDisk`，`:454–470`）一点就丢掉本地改动，不确认、不留副本，`loadDocumentText` 还会清空撤销记录（`EditorViewController.swift:713`）；「保留我的版本」（`:473–483`）却会先把对方的版本存成冲突副本。真冲突时点错这一下就找不回来。改法：「重新载入」前先确认，或者把本地版本也存一份副本。

验收：编辑并等它存好，在别的 App 里改同一个文件，回来应当直接载入新内容、不出横幅；只有还有未保存的输入时才出横幅。

### 3.【P1，归一化函数确认；调用路径代码推断】切到别的 App 会删掉文末空行，下一段被并进上一段

路径：

1. 进后台：`handleSceneDidEnterBackground` → `flushAllSessionsWithBackgroundTask(normalizeMarkdown: true)`（`AppModel.swift:852–855`、`:574–594`）→ 每个编辑过的会话执行 `normalizeMarkdownTrailingNewlineIfNeeded()`（`DocumentSession.swift:352–365`）→ `applyTrailingNewlineNormalization` 直接替换编辑器里的文字。切换标签页、新建标签页时也会做（`AppModel.swift:1492`、`:1507`）。
2. 因为第 2 条的 `hasUserEdited` 不归零，编辑过一次之后，每次切走都会做。
3. 实测 `TextNormalizer.normalizeMarkdownTrailingNewline`：`"第一段。\n\n"` → `"第一段。\n"`，`"第一段。\n\n\n"` → `"第一段。\n"`。
4. 场景：在文末按两次回车准备写下一段，切去别的 App 复制一句话，回来接着输入。新输入和上一段之间只剩一个换行，在 Markdown 里成了同一段（软换行）。光标被挪到新的结尾，撤销栈里还多出一步。

改法：编辑器里的文字不动，只在写盘的数据里归一化（`MarkdownDocument.contents(forType:)` 编码之前），或者只在真正关闭文稿时归一化。`lastPersistedText` 记归一化后的文本，外部修改的比对不受影响。

验收：文末按两次回车，进后台再回来，编辑器里两个换行都在；磁盘上的文件以单个换行结尾。

### 4.【P2，代码推断】粘贴图片

- **一律存成 PNG。** `DocumentSession.swift:624` 用 `image.pngData()`，入口 `FormatBarModule.swift:407` 只取 `UIPasteboard.general.image`。照片转成 PNG 体积会大好几倍，动图只剩第一帧，原格式和元数据也丢了。工作区以后进 Git，这个代价会很明显。改法：优先从剪贴板取原始数据（`public.jpeg`、`public.heic`、`com.compuserve.gif`、`public.png`），按原扩展名存。
- **同一秒内粘贴两次会互相覆盖。** 文件名 `img-yyyyMMdd-HHmmss.png` 只精确到秒（`:626–627`），又以 `.forReplacing` 加原子写入（`:633–635`）：第二张覆盖第一张，两个链接指向同一张图。改法：重名时加序号（可参照 `WorkspaceStore.uniqueFileName`，`WorkspaceStore.swift:1232`）。
- **拖入图片没做。** 编辑器没有拖放处理（没有 `UITextDropDelegate`，也没设 `pasteConfiguration`）。`docs/feature-backlog.md` 第一档写的是「粘贴或拖入图片」。
- **单独打开的文稿粘贴图片没反应。** 从「文件」App 单独打开的文稿没有权限在旁边建 `assets/`，保存失败后 `handleCustomPaste` 交回系统粘贴，什么也不会发生，也没有提示。至少要说明原因。

### 5.【P2，代码推断】大文件夹会卡主线程

- `WorkspaceStore.rescanAllWorkspaces()`（`WorkspaceStore.swift:643–648`）在主线程上同步递归扫描全部工作区，除了隐藏目录不跳过任何目录，也没有深度限制。新建（`:875`、`:892`、`:924`）、导入（`:942`）、改名（`:960`、`:972`）、复制（`:988`）、移动（`:1039`）、拷贝（`:1087`）、删除（`:1127`）、登记单文件（`:244`）、挂载和移除工作区之后都会调，共十几处。挂一个几千个文件的文件夹（比如带 `node_modules` 的仓库），每次文件操作都会卡一下。后台版本 `rescanAllWorkspacesAsync()` 已经有了，但只在回到前台时用。
- `prepareGlobalReplace`（`AppModel.swift:1102–1123`）在主线程上用 `NSFileCoordinator` 逐个读完所有没打开的文件。搜索走的是后台任务，替换前的统计没有。

改法：文件操作之后改用后台扫描，或者只增量更新受影响的目录；全局替换的统计放进后台任务，期间显示进度。

### 6.【P3】小问题

- **列表续行把分隔线当成列表项（确认）。** `ListContinuation.parse`（`ListContinuation.swift:41`）只看「符号加空格」，`* * *`、`- - -` 后面回车会插入 `* `、`- `。改法：先排除 CommonMark 的分隔线（三个以上同一种 `-`、`*`、`_`，中间只有空白）。
- **编译警告（代码推断）。** `EditorViewController.swift:889` 的 `deltaY` 和 `WorkspaceShell.swift:719` 的 `isLandscape` 算了没用。
- **`project.yml:98` 的 `INFOPLIST_KEY_UIObservationTrackingEnabled` 不起作用（代码推断）。** `INFOPLIST_KEY_*` 只在 `GENERATE_INFOPLIST_FILE = YES` 时生效，App 目标没设这一项（只有界面测试目标设了，`project.yml:113`），用的是自带的 `App/Resources/Info.plist`，里面也没有这个键。iOS 26 起这项默认开启，删掉即可。
- **`spikes/02-preview-web/package-lock.json` 里没有 `playwright`（确认）。** `npm ci` 报 lockfile 与 `package.json` 不同步而失败，只能用 `npm install`。重新生成 lockfile 再提交。

---

## 二、离阶段 1 完成与首次上架的缺口

| 项 | 现状 | 依据 |
| --- | --- | --- |
| 断链检查、反向链接 | App 里没有 JSContext 宿主，实验 03 的语言服务还没接进来 | `docs/roadmap.md`「阶段 1 从哪里开始」：JSContext 宿主阶段 1 就要接；`docs/feature-backlog.md` 第一档 |
| 拖入图片 | 没做；粘贴只能存 PNG（见第 4 条） | `docs/feature-backlog.md` 第一档 |
| iPhone Duo | 代码里没有针对 Duo 的处理。按 `docs/safari-tabs.md`，展开态会自动落到 iPad 的分栏布局，竖排工具栏的效果还待专项复核；`docs/scope.md` 里 Duo 布局仍是「待设计」 | 2027 年 4 月起提交审核必须附 Duo 截图（`docs/roadmap.md`） |
| 本地化 | 没有字符串目录（`.xcstrings`），也没用 `String(localized:)`。SwiftUI 的 `Text("…")` 字面量加上字符串目录就能提取；模型层的提示、警告和默认文件名（如「未命名.md」）是普通 `String`，要改造 | `README.md`「发行」：首发上欧盟区，界面做本地化 |
| App 图标 | `App/Assets.xcassets/AppIcon.appiconset` 只有 `Contents.json`，没有图片 | 没有图标不能提交审核 |
| 首次启动复制测试样例 | 「全特性样例」「CJK强调测试」「10万字长文」和 `assets/` 会复制进用户的「斟酌笔记」（`WorkspaceStore.swift:199–218`），没有限于调试版 | ADR-007：上架前再决定是否去掉 |
| 单文件打开的持久化 | 没存书签，重启后丢失（见第 1 条） | — |
| 真机验收 | 实验 01 的第 7、13、14、16 题，预览里的音频 | `docs/roadmap.md`「阶段 0 收尾」 |

---

## 三、建议的修复顺序

1. 第 1 条（丢字）。
2. 第 2、3 条。两条都挂在 `hasUserEdited` 上，一起改；判断逻辑先抽进 `Packages/`，写出失败的用例再改。
3. 冲突横幅「重新载入」的确认或副本。
4. 第 4、5 条。
5. 上架缺口里的样例复制、图标、本地化、Duo，按上架时间倒排。
