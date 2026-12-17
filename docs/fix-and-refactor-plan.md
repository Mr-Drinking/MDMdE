# 斟酌（MDMdE）审计汇总与分阶段修复重构计划

2026-12-15。基线版本：`v0.3.2`（构建 36，提交 `09b1d1d`；源码与修复提交 `1ab628a` 相同；本文已于 2026-12-15 对照 `2f72ad8` 完成一次逐项源码审计修订，并固化 `Q4–Q9` 决策）。

本文件把仓库既有的两份历史审计与两份外部独立交叉复核统合为单一行动清单，供后续新对话按阶段小步推进：

- 历史文档（本文件入库后已删除，原文可在 git 历史中查阅：`git log -p -- docs/audit-v0.1.9.md docs/audit-v0.3.2-35.md`）：
  - `docs/audit-v0.1.9.md`（2026-12-10/11，构建 13 `7840fce`；另：更早的 `audit-v0.1.3.md`、`audit-legal-v0.1.3.md`、`audit-v0.1.9-bars.md` 已按同样惯例删除，原文见 git 历史）
  - `docs/audit-v0.3.2-35.md`（2026-12-15，构建 35 `f22f4d6` → `1ab628a` 修复记录）
- 2026-12-15 针对 `1ab628a` / `09b1d1d` 的两份独立交叉复核（已全部对照仓库源码逐项核实）：
  - 静态推导复核（纯代码分析 + Node 局部实验）
  - 实测对照复核（iOS 27.2 模拟器构建 35 vs 构建 36 对照试验、Playwright WebKit 锚点实测与 4 条 iPhone UI 抽测）
- 2026-12-15 补充核查的两条 2026-12-13（`508cd67`）历史界面回归遗留项：
  - iPad 边栏 `testRenameRightAfterCreateKeepsLatestText` 的 `UICollectionView` 崩溃（当时未解决，2026-12-15 `v0.3.2 (35)` 在 `iPad Pro 13-inch (M5)` 仍复现，纳入 **阶段 1E**；已在 `934de77` 修复，根因见 1E 小节开头）
  - iPhone 顶栏收起态小胶囊下沿点按区 `testScrollChromeRestoresAfterRotationAndForeground`（竖屏已在 `13e922d` 修复；横屏按几何计算仍溢出 3pt 且构建 36 未重跑，已纳入 **阶段 2B**；模拟器上量到横屏点 `dy = 0.95` 没反应，已在 `bf22e71` 修复，见 2B 小节开头）
- 2026-12-15 晚，1A–1D 落地后的一次外部审计（Gemini，只读核查，没有重跑测试；以 `76d5a0f` 为准）。它的结论已逐条对照源码核对过：
  - 对已完成的 1A–1C 指出的残留问题：属实的已先写用例复现、再修正（`049a75c`、`bd4c965`、`ff78a0d`），没改的写明了原因，见第三节总览表与 `docs/decisions.md` 三条「审计跟进」。
  - 对待施工阶段（1E–4）与第五节验收命令的更正：并入了下文各小节的「审计补充」。标「已核对」的是这次对照源码确认过的事实，标「未核对」的只是转述，施工时要自己再看一眼。
  - **第四节引用的行号是 `09b1d1d` 基线上的。** 1A–1D 及其跟进提交之后，`DocumentSession.swift`、`AppModel.swift`、`CloudPreferencesSync.swift`、`WorkspaceShell.swift`、`WorkspaceStoreTests.swift`、`WorkspaceLogic.swift`、`docs/decisions.md` 的行号都已后移（`WorkspaceStore.swift` 没动，3D（原 3C）的六段切分仍然准确；`bf22e71` 以后从第 460 行起后移 2 行，见 3D 小节「施工前核对」；3D 做完以后这个文件已经拆成九个，本文里它的行号都是拆之前的）。施工时按符号名找，不要按行号。

---

## 一、总体结论与工程认识

### 1. 现状判定

> 本节是 `09b1d1d`（构建 36）基线上的判定快照，保留原样供对照。1A–1D 已于 2026-12-15 修复，当前进度以第三节总览表为准。

1. **撤回 `v0.3.2-35` 审计「P0（6/6）全部修复」的结论。** 当前存在 **3 项 P0 级问题**（构建 36 上 2 条静默丢失未保存输入的路径 + 1 条 iPad 边栏新建后改名的 `UICollectionView` 批量更新 `SIGABRT` 崩溃）与 **5 条实锤的 P1 并发/状态缺陷**（多数已在模拟器上通过对照用例或崩溃日志复现）。
2. **不要整批回退 `1ab628a`。** 该提交里的大量修复确实有效，整批回退会重新引入已验证的旧问题（见下方「已确认有效的基线」）。
3. **12-14 旧审计补丁无需再打。** `ICloudSyncService.swift:836` 起的 `ensureDownloaded` 已每次 `freshURL(...)` 清缓存；`AppModel.swift:1034` 起已保留未解析云端收藏并在初扫完成后给予 300 秒宽限。
4. **文档勘误（原 `audit-v0.3.2-35.md:52`）。** `scripts/third-party-notices.mjs` 仅导出函数、未处理 `--check` 参数；实际校验是在 `spikes/02-preview-web/build.mjs` 中调用执行的（82 组件通过），12 项测试仅属于 `scripts/cla.test.mjs`。

### 2. 为什么会频繁引入回归（根因复盘）

对比当前仓库体量（`09b1d1d`）：

- **编辑器层**（`App/Sources/Editor/`，按 ADR-012 模块化拆分）：16 个文件（`Editor/` 4 个 + `Modules/` 12 个）合计 4,437 行（其中 12 个文件在 22–245 行：`Modules/` 下 9 个、`Editor/` 下 3 个；另 4 个文件在 472–948 行）。本轮修复后几乎未引入恶性回归。
- **状态层**（`App/Sources/Model/`）：合计 11,393 行，三个文件占 84%：
  - `App/Sources/Model/AppModel.swift`：**4,126 行**（混合值类型、`SharedAppStore`、`WindowModel`、导航、搜索替换、弹窗互斥、外部移动恢复）
  - `App/Sources/Model/WorkspaceStore.swift`：**3,657 行**
  - `App/Sources/Model/DocumentSession.swift`：**1,831 行**（混合 `DocumentSession` 与 `DocumentSessionPool`）
  - 其余：`ICloudSyncService.swift`（1,004 行）、`CloudPreferencesSync.swift`（391 行）、`MarkdownDocument.swift`（384 行）

本轮交叉复核与历史回归核查抓出的 **8 项 P0/P1 中有 6 项在状态层**（1A×3 + 1B×2 + 1C×1；另 1D 在 `MarkdownCore`、1E 在界面层），根因排序如下：

1. **主因：隐式状态机 + 超大文件耦合。** 多个松散的布尔位/可选属性共同表达生命周期（如 `hasExternalConflict`、`wasDeletedRemotely`、`savingTask`、`hasReceivedInitialCloudState`、`pendingInitialFavorites`），跨几百行靠副作用而非返回值或显式事务通信。修 A 处时极易漏看 B 处依赖的同一不变量。
2. **重要放大因素：单次超大提交 + 缺少交错时序测试。** `1ab628a` 单次提交跨全栈修 40+ 项，条目间副作用互相撞击（如 P0-3 与 P0-4 合用丢稿、P0-2 补存与 `revert` 叠加放大）。原有 207 + 82 项单测全绿，但偏重单步正常路径，未覆盖「脏写时改时间戳」「保存中途切标签」「首轮同步前改收藏再换号」等交错状态转移。
3. **次因（工程卫生债）：正式构建直接依赖冻结实验目录。** `project.yml:42-60` 将 `spikes/02-preview-web/dist` 整目录打进 App，再靠 `postBuildScripts` 黑名单 `rm -rf`（第 57 行）删掉 `samples`、`demo.html`、`THIRD-PARTY-NOTICES.md`。它不是本轮 6 项状态层 P0/P1 回归的主因，但会导致黑名单清理脆弱、源码与产物漂移、跨层联调割裂以及与 `AGENTS.md` 冻结约定冲突；必须在接入阶段 1 语言服务（实验 03）之前清理。

> **核心重构原则：显式状态机优先于拆文件。** 如果只是机械地用 `extension` 把 4,000 行拆成 10 个文件，却继续共享同一堆散落的布尔位和裸回调，回归不会减少反而更难看全。必须先收口状态枚举、返回值与事务边界，再拆文件。

### 3. 已确认有效的基线（切勿误回退）

- `v0.1.9` 遗留的 6 项核心问题（单文件关页前保存与书签、`hasUserEdited` 误判冲突、后台/切页强行抹掉编辑器尾空行、粘贴图片原格式与拖放、主线程扫盘与替换统计、分隔线续行与 `UIObservationTrackingEnabled` 清理）均已落地；仅「尾空行保留」和「外部修改判冲突」在构建 36 因 `checkDiskForChanges` 无条件 `revert` 被部分破坏，将在阶段 1A 恢复。
- `1ab628a` 已复核成立且应保留的改动：
  - `MarkdownCore` 207/207、`MDMdEModelTests` 82/82、`cla.test.mjs` 12/12、预览 Playwright WebKit `verify.mjs`、语言服务 V8/JSC 四组（含关 JIT）均通过；Release 构建已剥离顶层 `samples/`（Debug 保留）。
  - **P0-1** 核心守卫（`isResolvingConflict` 进 `canEdit` 与 `onStateChanged` 但不进 `isWriteBlocked`、正本存在但读失败阻断覆盖、`refreshRemainingConflictStateAfterResolution` 复查剩余版本）。
  - **P0-2** 方向（`DocumentSessionPool.flushAllSaves` 改为各会话并发；`flushSaveIfNeeded` 支持保存期间新输入补存）。
  - **P0-4**（`markDeletedRemotely()` 同步置位闸门/横幅/停自动保存、`.Trashes` 识别、独立外部文稿外部改名迁移）。
  - **P0-5** 核心（`Documents/` 内未索引隐藏文件如 `.gitignore` 原地登记，不再挪进「外部文稿」）。
  - **P0-6**（`WorkspaceStore.mountExternalFolder` 去除 `workspaces.last!` 强解包，改为抛错）。
  - **P1-1 / P1-2**（格式栏文末无尾换行边界、已闭合块后文末空行 `isUnclosedAtEnd`）。
  - **P1-3** 已修部分（YAML 头闭合/破坏、缩进块缩短回退、Setext 下划线删除、多行加粗拆分）。
  - **P1-4**（「文件」App 文本类文件引用按附件处理，不插 `file://`）。
  - **P1-5 / P1-6**（`InlineParser` 与 `RichTextHTMLRenderer.isSafeHref` 安全过滤；`WorkspacePath.resolveLink` 与 `LocalLinkMatch` 跨作用域拦解码冒号）。
  - **P1-7**（YAML `WeakSet` 环检测与深度截断，共享引用不误判为环）。
  - **P1-8**（媒体真实路径复核、`ioQueue` 并发队列、Range 头合规与 stop 后不再回调）。
  - **P1-11 / P1-12 / P1-13 / P1-14**（根目录散文稿地址栏、`ObjectIdentifier` 焦点追踪、弹窗单一互斥槽、iCloud 初扫锁存与下载续期）。
  - **P2 / P3** 其余已修项（标签栏 `isClosable`/命中区/VoiceOver/居中、独立外部单文件移除文案与禁改名、边缘侧滑防逐帧读盘、`MovePickerSheet` 异步 Git 检测、地址栏清除取消中文组字、脚注跳过行号保持滚动单调、MathJax 样式表 DOM Clobbering 修补、`<picture>` 远程媒体计数、长按拷贝去 `mdmde-asset://`、移除 `fatalError`、清除 Swift 6 警告、`testflight.mjs`、`cla.mjs` 等）。

---

## 二、执行纪律（给新对话）

1. **开工前先读**：`AGENTS.md`、本文件，以及改动区域对应的 `docs/pitfalls.md` 章节与 `docs/decisions.md` 相关条目。
2. **遵守已拍板决策**：Q1–Q9 已由作者于 2026-12-15 拍板（见下表），直接照做。后续**仅当**出现未拍板的可见尺寸/设计改动（例如阶段 2B 横屏顶栏收起态修复若无法靠不改视觉尺寸的热区夹紧解决，需要调高顶栏或移动胶囊）或阶段 1E 只能靠测试加等待绕开时，先回来向作者说明确认。
3. **小步独立提交**：每次只做 **1 个子阶段**（如 `1A`、`1B`、`1C`），先补失败的回归测试再改实现，跑通该子阶段验收命令后立即做一次独立提交。**严禁**把多个子阶段打包成一个大提交。
4. **严格遵守仓库规则**：
   - 不手改 `.xcodeproj`；增删 Swift 文件或改 `project.yml` 后必须运行 `xcodegen generate`。
   - 新建 Swift/JS 正式源文件加注 GPLv3 第 7 条 SPDX 头（`GPL-3.0-only`，指向 `LINKING-EXCEPTION.md` 与 `TRADEMARKS.md`）。
   - 所有文本文件 UTF-8、无 BOM、LF；界面文字用简体中文且不加中西文/数字间的手动空格（盘古之白）。
   - 最低系统 iOS / iPadOS 27.2，不写向下兼容分支；Swift 6 语言模式（App 默认 MainActor、`Packages/` 不设默认隔离）。
   - 编辑器四铁律（纯文本存储、不访问 `layoutManager`、开行号标题不放大、中文不做斜体）。
   - 未在真机验证的项目一律标「未验证」，不要声称已验证。
5. **维护本文件进度**：每完成一个子阶段，在下方总览表勾选 `[x]` 并填上提交号与验证结果。

### 已拍板决策（作者定，2026-12-15）

| 编号 | 对应阶段 | 事项 | 结论 |
| --- | --- | --- | --- |
| Q1 | 阶段 2B | 外接键盘在文件树中按上下方向键 | **仅移动选中高亮，按回车打开**（不连开标签页、不误弹图片/PDF 全屏预览） |
| Q2 | 阶段 2C | `scripts/third-party-notices.mjs` 的 `--check` | **补充真正的 `--check` 命令行入口**，允许独立校验已生成的声明文件（同时保留 `build.mjs` 调用并修正 Exhibit B 误杀） |
| Q3 | 阶段 3D（原 3C） | `WorkspaceStore.swift`（3,657 行）拆分时机 | **立即拆**：完成 3A/3B 后紧接着拆，按现有 `// MARK:` 边界拆完。**2026-12-16 作者改**：先做 3C（原 3D-1），再拆，拆分改称 3D |
| Q4 | 阶段 1A | 有云端冲突但本机无未保存改动时关标签页/切文稿 | **统一阻断**：只要存在 `hasExternalConflict`，普通关页与切文稿同样拦下并弹补救框（同步按原因区分文案，避免误报「更改存不进」；注意不误拦无改动的只读非 UTF-8 文稿） |
| Q5 | 阶段 1C | KVS 首次开启同步（空缓存等待与本机/云端差异） | **先确认云端再由用户决定**：等待云端确认期间严格不写盘；**拿到云端状态后若有差异，直接弹窗询问「以云端为准 / 以本机为准 / 取消」**（取代 `docs/decisions.md:600` 的自动合并，施工时同步更新 `docs/decisions.md`）；**云端超时则提示并回退开关为关闭，同时提供「重试」按钮**；按 Apple ID 持久化「已首同步」标记，避免后续冷启动重复拦截 |
| Q6 | 阶段 1C | 切换 Apple ID（`AccountChange`）后的同步开关 | **自动关闭并提示一次**：若原先已开启，自动关闭同步开关（写回 `UserDefaults`）、清空旧暂存并把基线重设为当前本机值，记录一次性提示标记并在**下次打开 App（或当前已在前台）时提示一次**；若原先已关闭则保持关闭 |
| Q7 | 阶段 1D | 文件名、附件目录与备份名的 Unicode `Cf` 放行范围 | **只拦 `Cc` 控制符与换行，放行全部 `Cf`**（与 APFS / Finder 一致，有意不额外拦截 Bidi 双向控制符与纯零宽名）；统一覆盖 `FileTreeRules`、`AssetFolderRules`、`AttachmentMarkup` 与冲突备份名 |
| Q8 | 阶段 2C | `scripts/third-party-notices.mjs --check` 校验深度 | **轻量离线校验**：不依赖 `node_modules` 与 `esbuild`，默认校验已提交的声明文件（预览页 MD/JSON 与语言服务 MD）的格式、许可证白名单、无空全文及 MD/JSON 一致；漏依赖/产物漂移交给阶段 4 的 `build.mjs --check` |
| Q9 | 阶段 4 | 迁移预览目录后 `spikes/06-device-bench` 的处理 | **同步更新引用**：改指 `../../Web/Preview/dist` 并单独打包 `../../samples`，微调 `PreviewBench.swift` 路径，保持可构建运行 |

---

## 三、总览进度表

| 状态 | 阶段 | 目标 | 预计提交数 | 对应提交 / 验证备注 |
| :---: | --- | --- | :---: | --- |
| [x] | **1A** | `DocumentSession` 重载判别、保存串行化与关闭冲突拦截（P0×1 + P1×2） | 1 | `d1969b1`（2026-12-15）。`MarkdownCore` 214/214、`MDMdEModelTests` 90/90（iPhone 13 mini，iOS 27.3 模拟器），整包构建零警告；新增 8 条模型回归用例在旧实现上全部失败。另有 `0a13c31` 修两条 iCloud 用例对正式包标识和轮询时机的依赖。补救框的实际显示与真机项未验证。**审计跟进 `049a75c`**：原件已删后不再接受「转成 UTF-8 编辑」和磁盘重载（新增 1 条用例，旧实现上失败） |
| [x] | **1B** | 远端删除/移出离开保护与异步导航事务绑定（P0×1 + P1×1） | 1 | `866404b`（2026-12-15）。`MDMdEModelTests` 93/93（iPhone 13 mini，iOS 27.3 模拟器），整包构建零警告；新增 3 条回归用例在旧实现上全部失败。补救框的实际显示与真机项未验证。**审计跟进 `bd4c965`**：存盘刚落盘原件就被删时不误弹补救框、不误拦文件操作；离开途中标签页已被关掉不再弹框；关多页途中才被删的文稿不进「最近关闭」；后台标签页换页后清旧截图（新增 3 条用例，旧实现上全部失败，连跑 15 轮稳定） |
| [x] | **1C** | `CloudPreferencesSync` 显式阶段枚举、差异选择与换号自动关闭（P1×1） | 1 | `cd1d32e`（2026-12-15）。`MarkdownCore` 219/219、`MDMdEModelTests` 97/97（iPhone 13 mini，iOS 27.3 模拟器），整包构建零警告。施工时定下的 5 处（作者 2026-12-16 确认照此）见 `docs/decisions.md`「2026-12-15 补：打开同步先确认云端」：云端完全为空时不弹框直接以本机开始；超时弹框提前带上「以本机开始同步」；已经在同步时才收到晚到的 `InitialSyncChange` 会重新比对、不一样照样弹框；旧版本开着同步升级上来的设备不重新比对；拿不到账号标识（没登录、iCloud 云盘整个关着）不当成换了号。弹框与转圈没有在界面上看过（模拟器未登录 Apple 账号），真机项未验证。**审计跟进 `ff78a0d`**：空的「已确认账号」标记在拿到账号标识后补记（新增 1 条用例，旧实现上失败）；`MDMdEModelTests` 现为 105/105 |
| [x] | **1D** | 文件名、附件与备份名校验恢复 ZWJ/Cf 支持（P1/P2×1） | 1 | `357f8f7`（2026-12-15）。`MarkdownCore` 221/221、`MDMdEModelTests` 100/100（iPhone 13 mini，iOS 27.3 模拟器），整包构建零警告；新增 2 条规则用例和 3 条 App 侧用例在旧判定下全部失败。真机上用系统键盘输入这类名字未验证 |
| [x] | **1E** | iPad 边栏文件树改名与左滑删除 `UICollectionView` 崩溃（P0×1） | 1 | `934de77`（2026-12-15）。根因：左滑「删除」「移除」带 `role: .destructive`，SwiftUI 在调用按钮动作之前先把这一行从集合视图里删掉，而动作只是弹确认框、数据没变，集合视图少一行，确认后真的删掉就崩；改成普通按钮加 `.tint(.red)`。`iPad Pro 13-inch (M5)`（iOS 27.3 模拟器）`-test-iterations 5` 全过，每轮点两次「删除」，无新增 `MDMdE-*.ips`；`iPhone 13 mini` 2 轮全过；整包构建零警告。旧实现配修好的用例：3 轮都在新加的「确认框开着时行数不变」断言处失败，把这条断言改成只记录后 5 轮全崩。左滑按钮的样子、点「取消」后行数不变，在两台模拟器的横竖屏都看过。`MarkdownCore` 和 `MDMdEModelTests` 没有重跑（没改包和模型）。真机未验证 |
| [x] | **2A** | 预览标题锚点去重隔离与 Mermaid 主题切换并发修复 | 1 | `9524c4e`（2026-12-15）。`test/verify.mjs`（Playwright WebKit）连跑 3 轮全过：第 7 节改为带前缀，新加第 8 节（锚点）、第 9 节（Mermaid 换深浅色）；第 9 节在旧实现上 3 轮都失败（切回浅色后 8 张图里 7 张是深色）。整包构建（含 UI 测试目标）零警告。iPhone 13 mini（iOS 27.3 模拟器）上用不入库的临时 UI 用例点预览里的脚注引用和返回箭头，都滚到位。`MarkdownCore`、`MDMdEModelTests` 没有重跑（没改包和模型）。施工时补的几处见 2A 小节开头。真机未验证 |
| [x] | **2B** | 编辑器/界面/文件入口 P2 残留与横屏小胶囊点按区修复 | 1 | `bf22e71`（2026-12-16）。`MarkdownCore` 242/242、`MDMdEModelTests` 117/117（iPhone 13 mini，iOS 27.3 模拟器），`testScrollChromeRestoresAfterRotationAndForeground` 通过（新加的横屏 `dy = 0.95` 在旧实现上失败），整包构建（含 UI 测试目标）零警告，Release 包抽查通过。新增用例在旧实现上失败的：代码块 3 条、冲突处理 3 条、拆除补发 2 条、系统交来的文件 1 条、预览换文稿 1 条。「选用版本后显示 revert 读到的内容」没有在旧实现上有效复现（最初的写法在旧实现上没走到协调读取，改成确定性写法后没再跑旧实现），外部改名的预览用例改写后也没在旧实现上重跑。方向键和回车在模拟器上测不了，`FileTreeHighlightTests` 只测两头，它在旧视图上失败是因为旧视图不维护高亮，不等于复现了「方向键连开标签页」。两台模拟器的横竖屏看过截图：横屏小胶囊的点按区量到 `[5, 49]`；文件夹里的当前文稿那一行没有选中底色：文件夹行上的 `.selectionDisabled(true)` 连带让里面的文稿行都选不中（`1ab628a` 加的这一句，2B 之前的版本截图一样），方向键也因此进不了文件夹；2B 收尾补修 `555b2bb`，给文稿行加 `.selectionDisabled(false)`，`FileTreeHighlightTests` 改用文件夹里的文稿（补修前失败），截图里有了底色。补修后整套 `MDMdEModelTests` 116/117：`ICloudSyncTests.testAutoDetectICloudDriveAutoEnablesOnlyWhenNonEmptyAndRespectsExplicitDisable` 偶发失败（只等加载完成、不等扫描完），和补修无关，单独重跑 5 次都过。焦点离开列表后高亮留在原处：施工时这样定，作者 2026-12-16 确认（同「文件」App）。真机未验证 |
| [x] | **2C** | 脚手架脚本、Exhibit B 误报、`--check` 入口与测试有效性修复 | 1 | `27dbb9d`（2026-12-16）。`MarkdownCore` 243/243、`MDMdEModelTests` 119/119（iPhone 13 mini，iOS 27.3 模拟器）、`cla.test.mjs` 12/12、`third-party-notices.test.mjs` 9/9，`node scripts/third-party-notices.mjs --check` 通过（预览页 82、语言服务 27 个组件），整包构建（含 UI 测试目标）零警告。两个 JS 构建按新生成器重跑，`dist/` 一字未变（`LC_ALL=da_DK.UTF-8` 下也一样）。新用例对照旧写法都失败：在新脚本上换回旧的 Exhibit B 正则、OFL-1.1 放回通用白名单、入口按 `path.resolve` 比、不带语言环境的 `localeCompare`、去掉人工确认表；`f22f4d6` 的 `cla.mjs` 配改后的用例在 `HTTP 404` 处失败（配原用例照样通过）；去掉 `isSafeHref` 的控制符检查、去掉粘贴门控的 `!isFileReference` 也都失败。没有界面改动；`verify.mjs` 和语言服务的两套测试没有重跑（没改 `src/`），Release 包没有抽查（没改工程和产物）。施工时和计划写法不同的几处见 2C 小节开头 |
| [x] | **3A** | 重构拆分 `DocumentSession.swift`（基线 1,831 行，`ff78a0d` 时 1,952 行） | 1 | `33a81c1`，补修 `63164ad`，各窗口状态收成结构体 `717116f`（2026-12-16）。拆之前 2,050 行，拆成 `DocumentSession.swift`（1,376 行，`717116f` 后 1,397 行）、`DocumentSession+Conflict.swift`（280 行）、`DocumentSessionPool.swift`（429 行），副本命名和文件名时间戳下沉到 `MarkdownCore`（`BackupFileName`、`FileNameTimestamp`）。`MarkdownCore` 259/259（新增 16 条）、`MDMdEModelTests` 连跑 3 轮 354/354（每轮 118 条，iPhone 13 mini，iOS 27.3 模拟器；比 2C 少的一条搬进了包里），整包构建（含 UI 测试目标）零警告，Release 配置的模拟器构建通过、零警告。不改外部行为：按原文顺序和缩进逐行比对过，会话池 429 行里 424 行、冲突文件 280 行里 261 行、核心文件 1,376 行里 1,287 行与拆之前逐字相同，其余是 3A 小节开头列的改动。补修 `63164ad` 把 `33a81c1` 里放宽过头的三个符号收回私有（见 3A 小节开头）。**`717116f`（作者定做）**：会话替每个窗口记的十个集合收成一张表 `windows: [UUID: WindowState]`，先补 11 条多窗口用例（旧实现上 10 条通过，「只留下滚动位置的窗口」那条失败，新实现上全过）；`MDMdEModelTests` 连跑 2 轮 258/258（每轮 129 条），界面回归用例五条通过（iPhone 13 mini 上 `testOverviewReordersAcrossRowsAndKeepsSelection`、`testRotateWhileTypingKeepsContent`，`iPad Air 13-inch (M4)` 上 `testSwitchingBetweenEditAndSplitTabsOfSameDocument`、`testBothPanesDriveChromeAndSplitIsOmittedFromWideMenu`、`testIPadLandscapeSplitPreviewAfterKeyboardAndFindDoesNotCrash`），Debug、Release 模拟器构建零警告；iPad 上两个窗口同开一篇文稿没有在界面上看过，记进第六节。没有界面改动；`verify.mjs`、语言服务的测试、UI 回归用例没有重跑（没改 `src/` 和界面），Release 包里的资源没有抽查（没改工程和产物）。没有新的真机项，第六节里双真机冲突那几项仍未验证。施工时和计划写法不同的几处见 3A 小节开头 |
| [x] | **3B** | 重构拆分 `AppModel.swift`（基线 4,126 行，`ff78a0d` 时 4,328 行） | 1–2 | `d467a11`（2026-12-16）。拆之前 4,339 行，拆成八个文件：`AppModelTypes.swift`（378 行）、`SharedAppStore.swift`（1,041 行）、`WindowModel.swift`（711 行）和它的五个扩展文件 `+Tabs`（290 行）、`+Navigation`（662 行）、`+Search`（330 行）、`+FileOperations`（720 行）、`+Persistence`（371 行）。`MDMdEModelTests` 137/137（新增 8 条 `WindowModelTests`，在拆之前的实现上全部通过；拆完当时另连跑过 2 轮 274/274），界面回归用例四条通过（`testOverviewReordersAcrossRowsAndKeepsSelection`、`testRenameRightAfterCreateKeepsLatestText`、`testFilePanelContextShareAndPlusMenuCreatePrompt`、`testFolderShareCanBeReopenedAfterDismissal`），都在 iPhone 13 mini（iOS 27.3 模拟器）上；Debug（含 UI 测试目标）、Release 模拟器构建从头构建，零警告。不改外部行为：按行比对，新文件合计 4,503 行里 4,332 行与拆之前逐字相同，其余是文件头、`import`、分节标记和 3B 小节开头列的改动。带不变量的窗口状态仍然私有，放宽成 `internal` 的只有四个后台任务的句柄和一个只读查询。`SharedAppStore.swift` 没有再拆（原因见 3B 小节）。没有界面改动；`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`），iPad 上没有跑，Release 包里的资源没有抽查（没改工程和产物）。改了写法的三处记进了第六节，真机未验证 |
| [x] | **3C** | 查清各弹窗记的路径在改名、删除时怎么跟，跟着路径改标签页的重复循环收成 `BrowserTab` 上的方法（原 3D-1） | 1–2 | 修 `faaab84`，收方法 `18556df`（2026-12-16）。**查清**：补救框开着时文稿被删，改动没有丢（删除前会话已经存好关掉），但补救框不收，再点「存一份」什么都不做也不提示；另外复现了两处会做错对象的（删除确认框删掉替换进来的那一篇、移除确认框移掉顶了名字的另一个外部文件夹）。**修**：改名、删除、关 iCloud 广播进来时，问的是这些路径的确认框和补救框一起收起；每个字段怎么定的见 3C 小节的表。新增 7 条用例，旧实现上 6 条失败、「不管」的那一条通过。**收方法**：八处循环收成 `BrowserTab` 上的三个方法，`BrowserTab` 等四个类型下沉到 `MarkdownCore`，存取格式没变；先补 7 条用例，在收之前的实现上全部通过，包里另加 9 条。`MarkdownCore` 268/268、`MDMdEModelTests` 151/151（iPhone 13 mini，iOS 27.3 模拟器）；界面回归用例 `testRenameRightAfterCreateKeepsLatestText`（iPhone 13 mini 和 `iPad Air 13-inch (M4)`）、`testFilePanelContextShareAndPlusMenuCreatePrompt`、`testOverviewReordersAcrossRowsAndKeepsSelection`、`testNamingAlertWithSoftwareKeyboardAtMediumHeight`（iPhone 13 mini）通过；Debug（含 UI 测试目标）、Release 模拟器构建从头构建，零警告，Release 包抽查通过。没有界面改动；`verify.mjs`、语言服务的测试没有重跑（没改 `src/`）。两个窗口的情形只有模型层的用例，界面测试开不了第二个窗口，没有在界面上看过，记进第六节；真机未验证。看到但没有改的一处（`pruneStaleICloudTabs`，未验证）见 3C 小节 |
| [x] | **3D** | 重构拆分 `WorkspaceStore.swift`（3,657 行；原 3C） | 1 | `386c5a4`（2026-12-16）。拆之前 3,659 行，拆成九个文件：`WorkspaceStoreTypes.swift`（190 行）、`WorkspaceStore.swift`（1,264 行）和它的七个扩展文件 `+Queries`（213 行）、`+ExternalFiles`（242 行）、`+ICloud`（271 行）、`+Scanning`（269 行）、`+FileOperations`（382 行）、`+MoveCopy`（606 行）、`+Coordinator`（419 行）。会改状态的函数都留在核心文件里，存储属性的写入仍然私有；放宽成 `internal` 的是不可变的、只读的和不碰状态的函数，另有四个起了名字、给扩展文件调的方法。改了写法的只有两处（原地打开的外部文稿的登记表、根文件夹改名和删除以后跟着改的 ID 和附件设置），先补 7 条用例（`WorkspaceStoreStateTests`），在拆之前的实现上全部通过。`MDMdEModelTests` 158 项（iPhone 13 mini，iOS 27.3 模拟器）：主检出里连跑 4 轮，后 3 轮 158/158，第 1 轮 157/158，失败的是 `ICloudSyncTests.testPendingICloudLoadPreservesSavedFavoritesUntilContainerResolves`（只等加载完成、不等扫描完）；这一条单独连跑 15 次，拆之前和拆之后的实现都是第 1 次失败、其后 14 次通过，和拆分无关。主检出当时带着另一处没提交的诊断日志改动（`DiagLog`，不在这次提交里），所以另在一份只放进这次文件的干净检出里从头构建跑了一轮，158/158。诊断改动随后清掉了（作者定；是 3C 之后派出去查真机的会话留的，见 3C 小节），清掉以后旧写法的这条用例连跑 15 次都过：那次失败是诊断日志改了时序带出来的。这条和同样写法的 `testAutoDetectICloudDriveAutoEnablesOnlyWhenNonEmptyAndRespectsExplicitDisable` 改成等文件进了索引再断言（`edbc654`，只改测试），改完各连跑 15 次通过，整套 158/158。界面回归用例四条通过（`testRenameRightAfterCreateKeepsLatestText`、`testFilePanelContextShareAndPlusMenuCreatePrompt`、`testFolderShareCanBeReopenedAfterDismissal`、`testOverviewReordersAcrossRowsAndKeepsSelection`）；Debug（含 UI 测试目标）、Release 模拟器构建从头构建，零警告，Release 包抽查通过。不改外部行为：按行比对，原文 3,659 行里 3,578 行逐字留在新文件里，其余 81 行是 3D 小节开头列的改动。外部文件夹的挂载表和 iCloud 下载状态没有收成子对象（原因见 3D 小节，记为 3E-4、3E-3）。没有界面改动；`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`），iPad 上没有跑。改了写法的两处和模拟器上走不到的安全作用域记进了第六节，真机未验证 |
| [x] | **3E** | 拆完以后的结构收尾（3B、3D 施工时记下）：`SharedAppStore` 里 iCloud 云盘和偏好同步共用的状态（3E-1），`WorkspaceStore` 里工作区列表分成「算出」和「套上」两步（3E-2）、iCloud 下载状态（3E-3）、外部文件夹的挂载表（3E-4），几处小的重复（3E-5）；最后是作者 2026-12-16 定做的六件行为修正（3E-6） | 每项 1（3E-6 每件 1） | 作者 2026-12-16 定做。按编号顺序一项一个会话，不并行，见 3E 小节。**3E-1 完成**（`04f3350`，2026-12-16）：还没落盘的云端收藏、「这次改动不往云端推」、补建「斟酌笔记」的时机三样都收了，前后两样下沉到 `MarkdownCore`（`UnresolvedRemoteFavorites`、`ICloudSeedSchedule`），外部行为没改。先补 App 侧 9 条用例（收之前的实现上全部通过），包里新增 18 条；`MarkdownCore` 286/286，`MDMdEModelTests` 167/167 连跑 3 轮（iPhone 13 mini，iOS 27.3 模拟器），逐处改坏八处、对应的用例各自报错，界面回归用例两条通过，Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。宽限期和「等初扫完成再补建」在 App 侧测不到，只有包里的单元测试。`SharedAppStore.swift` 不拆（作者 2026-12-16 定）。补建的两个标记没有并成一个枚举（原因见 3E-1 小节）；施工时看到的一处行为（容器在初扫完成前离开可用，补建的请求跟着作废）作者同日定不改。真机、双设备未验证。**3E-2 完成**（`3c027d0`，2026-12-16）：`syncAppDocumentsAndCombineWorkspaces` 拆成 `makeWorkspaceList`（只算，不改 `workspaces`）和套上；重新扫描时列表带在快照里，和文件索引一起换上，1E 记过的中间态没有了。ID 仍在合成时分配；挂载、卸载外部文件夹时列表先于索引换上的先后没有动（作者 2026-12-16 定：只改挂载，放在 3E-4 里做；卸载不改）。先补 4 条用例（`WorkspaceListTests`）：三条在改之前的实现上通过，「列表和索引一起换上」那一条在改之前的实现上十次改动都对不上、改完全部对上。`MDMdEModelTests` 171/171 连跑 3 轮（iPhone 13 mini，iOS 27.3 模拟器）；界面回归用例 iPhone 13 mini 上两条各通过一次，iPad Pro 13 英寸（M5）上 `testRenameRightAfterCreateKeepsLatestText` 2 轮通过；iPhone 13 mini 上这一条另有两次卡在等不到 App 空闲（1E 记过的没查明的现象），重启模拟器以后新旧实现各连跑 3 轮都通过，没有迹象和改动有关。Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。真机未验证。**3E-3 完成**（`45cedff`，2026-12-16）：iCloud 文件的同步状态（七个存储属性）收成 `MarkdownCore.ICloudItemStatusTable`，值类型，每次改完自己重算文件夹的汇总；同一路径并发下载的去重单独成 `InFlightDownloads`，和 `WorkspaceStore` 之间靠成功、重新扫描、失败、撤下四个通知连着。`WorkspaceStore.swift` 1,284 行到 1,117 行，外部行为没改，存储属性的写入仍然私有。先补 App 侧 9 条用例（`ICloudDownloadStateTests`，收之前的实现上全部通过），包里新增 13 条，去重表 7 条。`MarkdownCore` 299/299，`MDMdEModelTests` 187/187 连跑 3 轮（iPhone 13 mini，iOS 27.3 模拟器）；逐处改坏 34 处（状态表 19 处、App 一侧 15 处），33 处有用例报错，剩下一处对调以后没有差别（见 3E-3 小节）；界面回归用例两条通过，Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。观察的粒度变粗了（原来六个属性各记依赖，现在一个），没有量过；真 iCloud 文件上未验证。**3E-4 完成**（`518d16f`，2026-12-16）：外部文件夹的挂载表（存进偏好的书签、解析出来的记录、占着的安全作用域，原来三份手工保持一致的记录）收成 `ExternalFolderMounts`，`WorkspaceStore` 只持有它；安全作用域的开始、结束改成靠凭据（`SecurityScopedFileAccess`，建的时候开始、释放的时候结束）配对，原来八处手工的结束访问和 `deinit` 没有了；开始、结束访问和书签做成了可以注入的（`SecurityScopeSystem`）。作者定的那一处行为改动做了：挂载、重新授权时工作区列表等扫描完和文件索引一起换上，卸载没改。`WorkspaceStore.swift` 1,117 行到 877 行。先补 15 条用例（`ExternalFolderMountTests`），`testRescanSwapsListAndIndexTogether` 加了挂载的六步；旧实现没有注入口，在只把十三处系统调用换成注入闭包的旧实现上，钉行为的 14 条通过（另连跑 5 轮）、针对改动的两条不过，收完全部通过。`MDMdEModelTests` 202/202 连跑 3 轮（iPhone 13 mini，iOS 27.3 模拟器）；逐处改坏 34 处，每处都有用例报错；界面回归用例两条通过，Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。施工时量到、和计划写法不同的：模拟器里临时目录开始访问返回 true（3D 时按文档推的「配对走不到」不对，是走得到但数不出来）；`mountExternalFolder` 的七个分支里有一个走不到，删了；没有另起三个操作的小类型，用了现成的凭据。读代码看到、没有改的几处（做不出书签的文件夹在下一次重新解析时从列表里掉了，等）见 3E-4 小节；做不出书签那一处作者同日定改（做不出书签就不挂），放进 3E-6 当第 6 件。真的文件提供器和安全作用域只有真机上有，未验证。**3E-5 完成**（`f799987`，2026-12-16）：计划记的三处重复各并成一份，外部行为没改：新建的入口（计划记了三个，长按菜单里同一种写法的两个一起并了）共用一个私有的 `requestCreate`；挪到 iCloud、本机根目录以后的收尾并成 `applyMovedToRoot(_:in:)`；`documentSession(for:)` 的三个回调先建成局部闭包、两处共用；全局替换统计中的标记和任务按 3B 的办法收回 `WindowModel.swift` 私有，只经三个方法一起改（没有改成由任务算出标记：现在的 `deinit` 里读不了被观察的属性，改成 `isolated deinit` 又超出这一项，见 3E-5 小节）。先补 7 条用例（`WindowModelTests`，旧实现上连跑 10 轮 70/70）；`MDMdEModelTests` 209/209 连跑 3 轮（iPhone 13 mini，iOS 27.3 模拟器），逐处改坏 17 处、每处都有用例报错，界面回归用例五条通过，Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。读代码看到、没有改的两处（`WindowModel` 里两个没有调用方的新建函数，存储对象里挪到两个根目录的函数大半相同）见 3E-5 小节。真机未验证。同日作者看了这几处以后定：全局替换功能整个去掉（`5d7c5a4`，3E-5 收的那一对状态和统计的两条用例随之没有了），两个没有调用方的新建函数删掉（`9d87132`），存储层挪到根目录的两个函数不急、先不并，见 3E-5 小节末尾。**3E-6 第 1 件完成**（`3262bb9`，2026-12-16）：iCloud 中途用不了时，开在标签页上、有没存改动的云端文稿和原件断开：写盘永久锁住、自动保存停下，标签页留着，横幅和补救框说的是 iCloud 用不了，离开时照 1B 问另存一份还是放弃，iCloud 恢复以后也不再写回原件。1B 的「原件已在别处被删」并进同一个状态：`DocumentSession.wasDeletedRemotely` 换成 `detachment`（`.deletedRemotely`、`.iCloudUnavailable`），补救框的原因加了 `PendingUnsavedClose.Reason.iCloudUnavailable`，第 2 件带回原因时直接用 `unsavedCloseReason`。换 Apple 账号时有没存改动的先断开、另存一份进本机「外部文稿」再放弃，不再先按原路径写盘，有另存的提示一次，另存失败的写明是哪几篇。先补 4 条用例（`ICloudUnsavedChangesTests`），改之前的实现上 4 条全部失败；`MDMdEModelTests` 211/211 连跑 3 轮（iPhone 13 mini，iOS 27.3 模拟器；之前一批连跑的第一轮里 3E-5 记过的那条粘贴用例超时一次，单独连跑 10 次都过）；逐处改坏 12 处，11 处有用例报错（没报错的一处是「不看标签页、有改动的一律锁上」，正常走不到，见 3E-6 小节），界面回归用例两条通过，Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。和计划写法不同的：没有改动的会话标签页照旧换成起始页，但会话不是马上关掉，照原来的规矩留在非活跃缓存里，没有改；只锁开在标签页上的。读代码推的（未验证）：退出 iCloud、关掉 iCloud 云盘时身份令牌多半也变了，走的是换账号那条路（另存、提示），不是锁住。横幅、补救框、提示的截图和用词待作者定（模拟器没登录 Apple 账号，界面上走不到）。真机未验证。**3E-6 第 2 件完成**（`713c581`，2026-12-16）：文件操作被打开着的文稿挡下时，错误带着挡住它的那一篇和原因（`FileOperationBlocked.unsaved(path:reason:)`，原因就是关页补救框的 `unsavedCloseReason`；`closeSessions(under:)` 带回，拷贝、共享前存盘的 `flushSaves(under:)` 也带），提示按原因各说一句（存不进、有冲突没处理、原件已在别处被删还有改动、iCloud 用不了时锁住的），单纯的冲突不再说成存不进去。提示框多一个「打开这篇文稿」（`WindowModel.openBlockingDocument`）：本窗口有标签页开着就切过去，没有就新开一个标签页、当前页不动，打开的是池里那个会话（开在另一个窗口、只留在池里、和原件断开以后文件列表里没有它的都一样）；在设置页里关 iCloud 云盘被挡下时先收起设置；提示框开着时那一篇在「文件」App 里被改名，跟着改；会话和文件都不在了提示找不到。入口逐个找过、都接上了：删除、改名、移动、挪到本地或 iCloud 根目录、生成副本、在此处粘贴、拷贝、共享、移除外部文件夹、关 iCloud 云盘。先补 6 条用例（新文件 `BlockedFileOperationTests` 5 条，`ICloudUnsavedChangesTests` 1 条），在改之前的实现上（只在草稿拷贝里补了让用例编译的三个接口，不带新行为）6 条全部失败（42 处）；`MDMdEModelTests` 217/217，`-test-iterations 3` 共 651 次全过（iPhone 13 mini，iOS 27.3 模拟器）；逐处改坏 23 处，每处都有用例报错；界面回归用例两条通过，Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。提示框在界面上没有看过（截图和用词待作者定），「挪到 iCloud 根目录」的入口没有用例。真机未验证。**3E-6 第 3 件完成**（`e3a3f25`，2026-12-16）：在「文件」App 里改名、移动开着的文稿，迁到新路径之前（要等重新扫描完工作区）标签页按旧路径照样取得到会话，文稿页不闪，预览还是那个网页视图、页面不重新加载。会话记下搬走之前的地址（`DocumentSession.addressBeforeExternalMove`；`MarkdownDocument` 在调 `super.presentedItemDidMove` 之前读出来交给会话），会话池按它认旧路径（`matchesFileOrAddressBeforeMove`），重新扫描完、迁移之前窗口直接取回搬走中的会话；处理完（迁到新路径、还在原路径、判成删除）、和原件断开、关掉时清掉。迁移的时机没改，拷贝、共享前的存盘仍按现在的文件认。先补 5 条用例（`PreviewTabTests` 改写 1 条，新文件 `ExternalDocumentMoveTests` 4 条，共用新文件 `SessionLookupWatcher`），改之前的实现上前四条全部失败（10 处：文稿页按旧路径取不到会话 8 处，网页视图换了一个、页面重新加载过各 1 处；预览那条另连跑 5 次，每次改名、移动都换了网页视图），第五条是新属性的白盒用例；`MDMdEModelTests` 221/221，`-test-iterations 3` 共 663 次全过（iPhone 13 mini，iOS 27.3 模拟器）；逐处改坏 12 处，每处都有用例报错；界面回归用例两条通过，Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。读代码看到、没有改的四处（这一小段里在新路径上又打开它会另开一个会话、迁移时被放弃，等）见 3E-6 第 3 件小节。文稿页不闪是模型测试里托管文稿页量的，界面上没有看过；真机未验证。**3E-6 第 4 件完成**（`0b4ee7a`，2026-12-16）：收藏不再因为找不到目标而自动清掉，只在用户明确的操作里去掉（取消收藏，在 App 里删掉，关 iCloud 云盘、换账号时清本机列表里的 iCloud 收藏，后两样照旧不推上云端），改名、移动照旧跟着改。原来按「找不到」清收藏的四处都去掉了：启动时按文件索引过滤、iCloud 状态落定后清（`pruneStalePathsAfterICloudResolution`，「最近项目」照旧清）、合并云端记录时本机没有文件的不进列表、过了宽限期不再带上推云端；`MarkdownCore.UnresolvedRemoteFavorites` 连同 9 条单元测试删了，云端来的收藏不管本机有没有文件都换算成逻辑路径进列表、推云端时原样带上（顶级文件夹还没有时按 `iCloud:<文件夹名>` 换算），只在容器接好、文件索引跟上以后并。起始页上找不到的显示成灰色（`WindowModel.favoriteStatus`，判断下沉到 `MarkdownCore.FavoriteStatus`），点了轻提示找不到；iCloud 用不了时 iCloud 收藏留着、灰着，点了提示 iCloud 用不了；iCloud 连接中、容器刚接好而文件索引还没跟上（新加的 `WorkspaceStore.isAwaitingICloudIndex`）照常显示，不闪灰。大小写施工时定为文件到了以后重新换算一次（每次重新扫描完再并一次云端记录），不在判断找得到时不区分大小写。先在改之前的实现上补 6 条用例钉住原来的表现（`FavoriteKeepingTests`，6 条全过），改完改写成 8 条，另改写 `SharedAppStoreCloudStateTests` 4 条、`ICloudSyncTests` 2 条；改写后的放回改之前的实现上（补了旧样子的垫片）App 侧 12 条失败（38 处），包里 9 条失败（16 处）。`MarkdownCore` 300/300（删 9 条、新增 10 条），`MDMdEModelTests` 229/229，`-test-iterations 3` 共 687 次全过（iPhone 13 mini，iOS 27.3 模拟器；加最后一条「索引跟上之前不并」之前另跑过一次 228 条的 3 轮，684 次全过）；逐处改坏 25 处（App 15 处、包里 10 处），每处都有用例报错；界面回归用例两条通过，Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。灰色、图标、轻提示在界面上没有看过（截图和用词待作者定）；读代码推的一处新出来的路（iCloud 用不了时移除 iCloud 收藏，同步开着的话恢复以后会回来）见 3E-6 第 4 件小节。真机未验证。**3E-6 第 5 件完成**（`5e3d3a3`，2026-12-17）：App 不再自己建「斟酌笔记」。用户在设置里打开「使用iCloud云盘」、容器接好以后，容器里没有「斟酌笔记」（和新建时一样判重，`WorkspaceStore.hasICloudDefaultWorkspaceEntry`）就问一次（`SharedAppStore.isAskingAboutICloudDefaultFolder`），已经有就不问；同步服务探测到容器里有东西自动打开的、以前就开着的都不问也不建。提示框照 1C 的挂法（`ICloudDefaultFolderPromptAlert`：设置页开着弹在设置页上，否则弹在主界面的弹窗槽上），按钮「等云端同步过来」（不建，开关开着，新文稿落在 iCloud 根目录）、「新建“斟酌笔记”」（没有同名的才建，展开 iCloud 那一节）、「取消」（走关闭 iCloud 云盘那一套，关不掉时提示「无法关闭iCloud云盘」）。要问的标记只在内存里，容器一时接不上就留着，关开关时连同提示框丢掉（计划没写，施工时定）；提示框开着就退出 App 下次不再问，关掉开关再开会再问。删了 `MarkdownCore.ICloudSeedSchedule`（连同 9 条单元测试）、初扫完成后补建、容器为空时自动建、「建过」标记和 `forceIfMissing`。先补 3 条用例钉住原来的表现，连同原有的 5 条共 8 条在改之前的实现上通过（连同收藏的 5 条连跑 5 轮 65/65），改完 5 条失败、3 条照旧；改写成 `SharedAppStoreCloudStateTests` 14 条（原来 4 条）、`ICloudSyncTests` 1 条，另有两处测试环境改成容器里先放好「斟酌笔记」；改写后的放回改之前的实现上（补了旧样子的垫片：从来不问）10 条失败（30 处）。`MarkdownCore` 291/291（删 9 条），`MDMdEModelTests` 239/239，`-test-iterations 3` 共 717 次全过（iPhone 13 mini，iOS 27.3 模拟器；原来那台 iPhone 13 mini 开工前已被删掉，新建了一台同型号的）；逐处改坏 15 处，每处都有用例报错；界面回归用例两条通过（设置页转屏、文件面板「＋」的命名框），Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。提示框在界面上没有看过（模拟器没登录 Apple 账号，开关是灰的；截图和用词待作者定）；`ICloudSyncService` 里初扫完成的回调没人用了、没删，见 3E-6 第 5 件小节。真机、双设备未验证。**3E-6 第 6 件完成**（`31b3608`，2026-12-17）：做不出书签的外部文件夹不挂了。`ExternalFolderMounts.mount` 做不出书签时在改表之前抛错：文件夹读不了的照旧报读不了，读得了的报斟酌记不住这个位置（新的 `ExternalFolderNotRememberableError`，带文件夹的显示名；提示框标题照旧「无法打开文件夹」，说明「斟酌无法记住“文件夹名”的位置。」）。新挂、重复挂同一个目录、重新授权都一样：挂载表、偏好里的书签、工作区列表、文件索引都不动，等重新授权的那一行仍然等着。`mountWithoutBookmark` 连同三个分支删了，挂上的外部文件夹一定有存下来的书签；「刚做的书签解析不回来、这次运行直接用选的地址」那一条没动。各个入口（「打开文件夹…」、文件夹行上的「重新选择…」、拖进文件面板、在「文件」App 里用斟酌打开）都走 `WindowModel.mountFolder`，一起改了。先在改之前的实现上钉住原来的表现：`ExternalFolderMountTests` 里做不出书签的三条补了偏好里书签的断言，另补一条从窗口挂的，这个文件 16 条在改之前的实现上通过（连跑 5 轮 80/80），改完这 4 条失败、12 条照旧；改写成 4 条（新挂和读不了的报错、重复挂、重新授权、窗口上的提示框），放回改之前的实现上（补了错误类型的垫片）4 条全部失败（16 处）。`MDMdEModelTests` 240/240，`-test-iterations 3` 共 720 次全过（iPhone 13 mini，iOS 27.3 模拟器）；逐处改坏 9 处，每处都有用例报错（3E-4 反向核对里「做不出书签的挂载 6 处」随之作废）；界面回归用例两条通过（`testFilePanelContextShareAndPlusMenuCreatePrompt`、`testFileTreeSectionsAndToolbarMenu`），Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。提示框在界面上没有看过（模拟器上要临时改代码才弹得出来，截图和用词待作者定）；读代码看到、没有改的三处（拖进文件面板的地址做不做得出书签没查过，等）见 3E-6 第 6 件小节。真机上什么位置做不出书签没有查过，未验证。3E-6 六件都做完了，3E 打勾。**3E-6 补：另存副本以后不再挡文件操作**（`0935541`，2026-12-17；作者看过第 2、4 件截图以后定的几处之一）：和原件断开的文稿横幅上「另存副本」成功以后改动算已经留下（`DocumentSession.hasUnkeptChanges`），删除、改名、移动它所在的文件夹和拷贝、共享不再被它挡下，从标签栏、总览关它、同标签换文稿不再问，换 Apple 账号时不再另存一份；之后字又变了，又挡、又问。被挡下的提示③④改成让用户到那一页点「另存副本」或「关闭标签页」。新增 6 条用例，前 5 条在改之前的实现上全部失败（30 处），第 6 条钉原来的表现；`MDMdEModelTests` 246/246，`-test-iterations 3` 共 738 次全过（iPhone 13 mini，iOS 27.3 模拟器）；逐处改坏 12 处，11 处有用例报错（没报错的一处用例走不到，见 3E-6 小节末尾）；界面回归用例两条通过，增量构建零警告。界面上没有看过，真机未验证。**3E-6 补：「打开这篇文稿」用掉空的起始页**（`b41ae7e`，2026-12-17；同是作者看过截图以后定的）：文件操作被挡下时提示框上的「打开这篇文稿」，本窗口没有标签页开着它、当前页又是空的起始页（停在起始页、不能后退）时就在这一页打开，不另开新标签页；判断和从文件列表打开共用 `MarkdownCore.BrowserTab.isEmptyStartPage`（原来写在 `openFileFromFileTree` 里），其余规则不变。新增 3 条用例、改写 1 条，新增的第 1 条和改写的那条在改之前的实现上失败（8 处），另两条钉原来的表现；`MarkdownCore` 292/292，`MDMdEModelTests` 249/249，`-test-iterations 3` 共 747 次全过（iPhone 13 mini，iOS 27.3 模拟器）；逐处改坏 9 处，每处都有用例报错；界面回归用例两条通过，增量构建零警告。界面上没有看过，真机未验证。**3E-6 补：迁完之前在新路径上又打开不另开一份**（`8ad3543`，2026-12-17；同是作者看过截图以后定的，第 3 件读代码看到的老问题①）：在「文件」App 里改名、移动开着的文稿以后、斟酌迁到新路径以前，在新路径上又打开这篇（文件列表、链接、最近项目、另一个窗口），会话池借出正在搬的那个会话（`DocumentSessionPool.existingSession(for:)` 认会话现在打开的那个文件，只认正在搬的），不再另开一份、迁移时把它放弃丢字；迁完以后所有标签页都在新路径上、同一个会话。新增 4 条用例，在改之前的实现上全部失败（18 处）；`MDMdEModelTests` 253/253，`-test-iterations 3` 共 759 次全过（iPhone 13 mini，iOS 27.3 模拟器）；逐处改坏 3 处，两处有用例报错（没报错的一处只在同一个文件同时挂在两个逻辑路径下才有差别，见 3E-6 小节末尾）；界面回归用例两条通过，增量构建零警告。界面上没有看过，真机未验证。**3E-6 补：迁完之前连着搬两次不当成已删除**（`05b7e53`，2026-12-17；同是作者看过截图以后定的，第 3 件读代码看到的老问题②）：在「文件」App 里连着搬两次（改名以后马上又移动，第一次的重新扫描还没完），第一次的处理看到会话还在搬、现在打开的已经不是这一次的新地址，就交给后一次（`SharedAppStore.handleExternalDocumentMove`），不再判成在别处被删除，也不迁到已经不在的中间路径上；最后迁到最终位置，没断开、不出横幅、同一个会话，两次处理之间旧路径照样认得它；真的没了的（后来挪出工作区、进废纸篓、搬了以后在别处被直接删掉）照旧判删除。新增 4 条用例，前 3 条在改之前的实现上失败（15 处），第 4 条钉原来的表现；`MDMdEModelTests` 257/257，`-test-iterations 3` 共 771 次全过（iPhone 13 mini，iOS 27.3 模拟器）；逐处改坏 6 处，5 处有用例报错（没报错的一处按地址写法比，模拟器上造不出写法不同的地址，见 3E-6 小节末尾）；界面回归用例两条通过，增量构建零警告。原地打开的外部文稿连着搬两次没改（读代码看到的，未验证）。界面上没有看过，真机未验证。**3E-6 补：iCloud 不可用时移除 iCloud 收藏也推上云端**（`514aeb3`，2026-12-17；同是作者看过截图以后定的，第 4 件读代码看到的那一条）：iCloud 不可用（容器接不上、映射表为空）时移除的（和收藏回来的）iCloud 收藏也推上云端，恢复以后按云端记录并时不再回来；只把这一次的改动套到云端此刻的记录上（`MarkdownCore.ICloudFavoriteCodec.canonicalFavorites(applyingLocalChangesFrom:to:onto:roots:)`，不在映射表里的 `iCloud:` 路径去前缀换算），不整份推本机列表（不可用时本机列表不和云端记录并，整份推会盖掉别的设备这期间的改动，还会把换账号清过的列表推上去）；关 iCloud 云盘、换账号时清本机列表，收藏同步关着时，照旧不推。新增 4 条用例，前 3 条在改之前的实现上失败（11 处），第 4 条钉原来的表现，包里新增 6 条；`MarkdownCore` 298/298，`MDMdEModelTests` 261/261，`-test-iterations 3` 共 783 次全过（iPhone 13 mini，iOS 27.3 模拟器）；逐处改坏 11 处，10 处有用例报错（没报错的一处是收藏同步开没开的两道检查里重复的那一道，见 3E-6 小节末尾）；界面回归用例两条通过，增量构建零警告。连接中移除照旧会回来（读代码看到的，未验证）。真机未验证。 **3E-6 补：界面文字里的「改动」换成「更改」**（用词，2026-12-17；同是作者看过截图以后定的）：提示框、横幅、按钮、轻提示里的 24 处「改动」和另存的副本的文件名（「原名 (未保存的更改 时间)」）一起换了，「没存进去的改动」这类说法写成「未保存的更改」（Apple 现在的说法，和斟酌别处的「保存」一致）；只换这个词，「用不了」等别的用词留给后面几处。`MarkdownCore` 298/298，`MDMdEModelTests` 261/261（iPhone 13 mini，iOS 27.3 模拟器），增量构建零警告；改过断言的用例在改之前的实现上 9 条失败；`App/UITests` 里没有用到这些字的用例。界面上没有看过，截图和用词待作者早上定，真机未验证。 **3E-6 补：新加的提示按 Apple 口吻改写，「用不了」改「不可用」，灰色收藏不另画图标**（用词和样子，2026-12-17；同是作者看过截图以后定的）：第 1、2、4、5 件新加的横幅、补救框、换账号提示、被挡下的四种说明、轻提示、旁白、「斟酌笔记」提示框按系统 App 的说法改写（「无法」「尚未」「已被移动或删除」「不可用」，句子短），界面上不再有「用不了」；按钮「打开这篇文稿」改叫「打开文稿」、「等云端同步过来」改叫「等待同步」，iCloud 不可用那一种补救框上另存一份的按钮叫「另存副本」；第 4 件三句轻提示用作者定稿的；灰着的收藏按是不是文件夹画正常图标（灰着的都不在文件索引里，实际都是文稿的图标）。`MarkdownCore` 298/298，`MDMdEModelTests` 261/261（iPhone 13 mini，iOS 27.3 模拟器），增量构建零警告；改过断言的用例在改之前的实现上 9 条失败；`App/UITests` 里没有用到这些字的用例。界面上没有看过，截图和用词待作者早上定，真机未验证。 **3E-6 补：补救框的按钮都叫「另存副本」，旧提示按 Apple 口吻改写，iCloud 恢复以后标题去掉「iCloud不可用，」**（用词，2026-12-17 早上，`96fab1c`；作者看过问题清单以后定的）：补救框四种原因另存一份的按钮都叫「另存副本」，存不进、有冲突、原件已删的标题和说明，「已删除」「冲突」两个横幅照作者拟的文字改，没有更改的冲突那个按钮叫「稍后解决」；换账号有没能另存的，标题「无法另存全部更改」；因 iCloud 不可用锁住的文稿，只在 App 此刻 iCloud 不可用时标题带「iCloud不可用，」，恢复以后去掉，横幅开着时跟着变。取字收进模型层（`UnsavedChangesWording.swift`），界面只取用。新增 11 条用例、改 1 条，在改之前的实现上 12 条失败（28 处）；`MDMdEModelTests` 272/272，改过的两个类连跑 3 轮共 60 次全过，`MarkdownCore` 298/298（iPhone 13 mini，iOS 27.3 模拟器），Debug 从头构建零警告。同时定的用「保存」不换「存储」、副本文件名保留「更改」，不用改代码。界面上没有看过（待截图），真机未验证；iCloud 仍不可用时回到前台重新探容器的那一小段，标题会去掉前半句再加回来（读代码看到的，待作者定）。 **3E-6 补：挂整个「我的iPhone」时那一行叫「我的iPhone」**（外部文件夹，2026-12-17 早上，`2192aaa`；作者看过问题清单以后定的）：用「打开文件夹…」新挂的整个「我的iPhone」那一行叫「我的iPhone」（iPad 上「我的iPad」），不再叫「本地文件」，和节标题同一处拼；取名挪进 `MarkdownCore.ExternalFolderNaming`。已经挂着、存成「本地文件」的不改名（名字是逻辑路径的第一段），对着它再选一次「我的iPhone」时照原来的规则改名，标签页、收藏跟着改。外部文件夹别的照现状（「Documents」、不加一次性提示、`shareddocuments://` 留着）。新增 8 条用例，在改之前的实现上 5 条失败（39 处）；`MarkdownCore` 302/302，`MDMdEModelTests` 276/276，改过的类连跑 3 轮共 60 次全过（iPhone 13 mini，iOS 27.3 模拟器），零警告。界面上没有看过（待截图），真机未验证；地址栏只写「我的iPhone/a.md」时「我的iPhone」先当成节前缀（原来就这样，临时探针跑过，待作者定）。 |
| [ ] | **4** | 将预览前端从 `spikes/02-preview-web` 迁入 `Web/Preview/` 并改白名单输出 | 1–2 | Q9 已定 |

> **编号调整（2026-12-16）**：作者定把「跟着路径改标签页」提到拆 `WorkspaceStore` 之前，阶段 3 后半的编号跟着改：现在的 3C 是原 3D-1，3D 是原 3C（拆 `WorkspaceStore`），3E 是原 3D-2 和几处小的重复。`ecbac8f` 提交说明里的「3D」指现在的 3C 和 3E。

> **建议发布节奏**：完成 **阶段 1（1A–1E）** 后即可打包下一版 TestFlight（构建 37）止血；随后推进阶段 2–4。

---

## 四、分阶段详细计划

### 阶段 1：数据安全止血与显式状态机（P0 / P1）

#### 1A. `DocumentSession`：重载判别、保存串行化与关闭冲突拦截

- **问题 1（P0，新引入）**：外部仅修改文件时间戳、内容未变时，保存直接清掉用户输入并抹掉编辑器保留的尾空行。
  - 位置：`App/Sources/Model/DocumentSession.swift:673-676`、`797-827`、`1023-1086`、`1119-1122`、`1404-1406`；`App/Sources/Model/MarkdownDocument.swift:245-271`。
  - 根因：磁盘文本与编码等于 `document.lastSavedContents` 时，`handleExternalReload` 直接 `return`；外层 `checkDiskForChanges` 仅判断 `!hasExternalConflict` 就执行 `document.revert(toContentsOf:)` + `applyReloadedContents(decoded)`，清掉脏标记与未保存文字，`flushSaveIfNeeded` 随后返回 `true`。此外：落盘记录修改时间用 `resourceValues(.contentModificationDateKey)`，比较时用 `FileManager.attributesOfItem[.modificationDate]`，两处口径不一致（且 `MarkdownDocument.writeContents` 通过非结构化 `Task { @MainActor in onDidSaveToDisk?(savedModDate) }` 回传，可能晚于 `document.save` 完成一拍）；`coordinatedDecodeDisk()` 丢弃了 `modDate`；`checkExternalModification()` 挂起在 `await checkDiskForChanges()` 期间 `savingTask` 仍为 `nil`，可能与 `flushSaveIfNeeded()` 或再次触发的 `presentedItemDidChange` 并发重叠。
  - 改法：
    1. 让 `handleExternalReload` 拆分为纯判定/显式枚举 `DiskReloadResult`（`.unchanged` / `.reloaded` / `.conflict`），不再靠副作用布尔位传意；将 `coordinatedDecodeDisk()` 改为基于 `coordinatedReadDataWithModDate()`，在同一次 `NSFileCoordinator` 读块内同时拿到 `(data, modDate)` 消除 TOCTOU。
    2. 新增**同步递增**的 `mutationRevision`（在 `handleUserTextEdit`、`applyExternalBatchReplacement`、`confirmConvertToUTF8AndEdit` 入口立即 `+1`），**不要用 `textRevision`**（`handleUserTextEdit` 中 `textRevision` 有 260ms 防抖，会漏检 `await` 期间的新输入）。
    3. `checkDiskForChanges` 仅在 `.reloaded` 时同步刷新 `UIDocument`（调用 `revert` 并检查返回值）。注意 `document.revert(toContentsOf:)` 会重入 `MarkdownDocument.load(fromContents:)` → `onExternalReload`：须先判别再 `revert`，避免 `revert` 返回后再次用陈旧 `decoded` 覆盖 `revert` 期间刚载入的新版磁盘内容或刚触发的冲突态；异步返回后同时复核 `mutationRevision`、`isClosed`、`wasDeletedRemotely`、`hasExternalConflict` 与 `hasPendingChanges`。
    4. 对 `checkDiskForChanges()` 做串行化/合并（共享在途检查任务），防止 `checkExternalModification()` 与 `flushSaveIfNeeded()` 并发重叠。
    5. `.unchanged` 时**严禁**调用 `revert` 或 `applyReloadedContents`，仅更新 `knownDiskModificationDate = diskDate`（必要且无未保存改动时才同步 `document.fileModificationDate`；并在模拟器单测中确认脏写态不更新 `document.fileModificationDate` 时后续 `autosave` 是否受影响）。
    6. 统一修改时间读取辅助函数（全部清缓存后读 `resourceValues(.contentModificationDateKey)`）。
- **问题 2（P1，新引入）**：`flushSaveIfNeeded` 多个等待者唤醒后会并发发起重复保存并提前清空 `savingTask`。
  - 位置：`App/Sources/Model/DocumentSession.swift:658-694`。
  - 根因：多个调用者在 `await existing.value` 同时恢复后，未重新检查 `savingTask`，各自创建新 `Task` 覆盖 `savingTask`，先完成者的 `defer { self.savingTask = nil }` 会在后一笔仍在写盘时把引用置空，导致依赖 `savingTask == nil` 的 `checkExternalModification` 误判。
  - 改法：将 `if let existing = savingTask` 改为 `while let existing = savingTask`，且将「等待已有在途保存」与「自己发起补存」的上限保护分开（例如最多补存 8 轮防活锁），避免命中上限时仍有 `savingTask` 在途却返回 `false`；确保 `while` 退出到写入 `savingTask = task` 之间**无任何 `await`**；给每笔保存任务绑定唯一 `UUID`（或比较任务身份），`defer` 仅在仍是当前任务时清空 `savingTask`。因 `savingTask`（`L196`）为 `private`，另提供内部只读 `isSaving: Bool` 供单测断言。
- **问题 3（P1，违反 ADR，Q4 已定）**：有未解决冲突但本机无未保存改动时，关闭 iCloud 云盘开关、普通关页与切文稿均未被阻断。
  - 位置：`App/Sources/Model/DocumentSession.swift:658-668`、`729-746`、`1432`、`1691-1709`、`1782`；`App/Sources/UI/WorkspaceShell.swift:724-744`；约定见 `docs/decisions.md:590`。
  - 根因：`flushSaveIfNeeded` 第 667 行 `guard isLoaded, !isClosed, hasPendingChanges else { return true }` 位于 `!document.isWriteBlocked` 检查之前，干净但 `hasExternalConflict == true` 的会话在 `saveAndCloseDocument()`、`leaveCurrentDocumentIfNeeded()` 与 `closeAfterSavingStandaloneTabs()` 中均直接返回 `true`。若只拦截 `saveAndCloseDocument()` 而不改 `flushSaveIfNeeded()`，普通关页会放行而 `pruneUnused`（`L1782`）会静默忽略 `closeAndRemove` 返回的 `false`，导致已关标签页的冲突会话泄漏在池中。
  - 改法（按 Q4 统一阻断）：
    1. 在 `flushSaveIfNeeded()` 中、位于 `guard isLoaded, !isClosed, hasPendingChanges else { return true }` **之前**，显式前置 `guard !hasExternalConflict else { return false }` 与 `guard !wasDeletedRemotely else { return false }`。**严禁把整条 `guard !document.isWriteBlocked` 提前**，否则无改动的只读非 UTF-8 文稿（`requiresUTF8Conversion == true`）也会被误拦无法关闭。
    2. 在 `saveAndCloseDocument()` 进入 `document.close()` 之前保留 `!hasExternalConflict` 兜底检查（防止冲突在 `openingTask` 或 `flushSaveIfNeeded` 期间到达），并确认不影响显式放弃路径 `discardAndCloseDocument()`。
    3. 为 `PendingUnsavedClose` 增加原因字段（如 `.saveFailed` / `.conflict(hasLocalChanges: Bool)` / `.deletedRemotely`）并同步更新 `WorkspaceShell.swift:724-744` 文案（无本地改动的冲突不误写「更改存不进」，说明可直接关闭标签页、冲突版本保留在磁盘，或取消留在此页解决）；同步微调 `FileOperationBlocked.unsaved`（`L1432`）文案，避免把纯冲突笼统写成「有改动存不进去」。
- **回归测试**（写入 `App/Tests/DocumentSessionTests.swift` 与 `App/Tests/ICloudSyncTests.swift`）：
  1. `testTouchWhileDirtyPreservesEdits`：打开文稿 → 编辑为 `"新输入。"` → `setAttributes([.modificationDate: Date().addingTimeInterval(5)])` → `flushSaveIfNeeded()` 返回 `true`、`currentText == "新输入。"`、磁盘内容为 `"新输入。\n"`。
  2. `testTouchWhileCleanPreservesTrailingBlankLine`：打开并保存后在编辑器保留文末双换行 → 外部仅更新 `modificationDate` → 检查外部修改/保存后编辑器尾空行仍在。
  3. `testTypingDuringExternalReloadOrRevertNotOverwritten`：外部修改触发重载、`checkDiskForChanges` 在 `await` 期间（260ms 防抖内）同步发生新输入 → 确认 `mutationRevision` 拦截旧快照覆盖，新输入保留。
  4. `testConcurrentFlushWhileSavingSerializesFollowUp`：编辑 `"第一版"` → 在 `document.textProvider` 首次取快照时改为 `"第二版"` 并记录快照序列 → 4 个并发 `Task { await session.flushSaveIfNeeded() }` 全部返回 `true` → 磁盘最终为 `"第二版\n"`，且快照序列为 `["第一版", "第二版"]`（无重复并发补存，并通过 `session.isSaving` 断言不会被提前置空）。
  5. `testDisableICloudDriveBlockedByCleanConflict`：打开 `iCloud:笔记.md`（无本地未保存改动）→ 置 `session.hasExternalConflict = true` → `shared.disableICloudDrive()` 返回非空错误且 `session.isClosed == false`。
  6. `testCloseCleanConflictTabPromptsAndCleanLegacyEncodingCloses`：无本地改动但 `hasExternalConflict == true` 时 `closeTab` / `openFile` 触发 `pendingUnsavedClose`（原因标记为无本地改动冲突）、不泄漏会话；无改动的 UTF-16 只读文稿（`requiresUTF8Conversion == true`）仍可直接关闭。

#### 1B. `AppModel`：远端删除/移出离开保护与异步导航事务绑定

- **问题 1（P0，P0-3 与 P0-4 合用暴露）**：文稿被移出工作区或外部删除后，普通关页、返回或同标签换文稿无提示直接丢弃未保存输入。
  - 位置：`App/Sources/Model/AppModel.swift:897-917`、`2460-2504`、`2534-2540`；`App/Sources/Model/DocumentSession.swift:1763-1799`。
  - 根因：`leaveCurrentDocumentIfNeeded` 与 `closeAfterSavingStandaloneTabs` 都因 `!session.wasDeletedRemotely` 直接放行；最后一个引用离开后 `pruneUnused` → `closeAndRemove` 看到 `wasDeletedRemotely` 立即调用 `discardAndCloseDocument()` 销毁会话。
  - 改法：
    1. 将 `DocumentSession.hasPendingChanges`（`L696`，当前 `fileprivate`）包装为同模块可读的 `hasUnsavedChanges`（`isLoaded && hasPendingChanges`，避免未加载会话误弹）。
    2. 在 `leaveCurrentDocumentIfNeeded` 与 `closeAfterSavingStandaloneTabs` 中，当最后一个引用即将离开且 `session.wasDeletedRemotely`：
       - 若存在未保存改动（`hasUnsavedChanges`）：**不要跳过，也不要尝试写回旧路径**，先置 `isSavingBeforeClose` / `pendingUnsavedClose`（原因 `.deletedRemotely`）再 `dismissKeyboard()`，并调用 `requestOverviewDismiss()`（`closeAfterSavingStandaloneTabs` 同时 `selectTab`），弹出 `pendingUnsavedClose`（提供另存副本到「外部文稿」、明确放弃改动、取消），另存成功前保留会话。
       - 若无未保存改动：直接放行并正常清理。
    3. 保留删除横幅上显式点击「关闭」按钮的直接放弃语义（核对 `resolveUnsavedClose` 对 `wasDeletedRemotely` 的另存与放弃分支）；通过 `closeTab` / `closeOtherTabs` / `closeAllTabs` 关闭已远端删除标签页（含无改动或点「放弃更改」后）时，向 `finishClosingTab` 传 `recordInHistory: false`，避免把已删文稿写入「最近关闭」。
    4. **收紧 `closeSessions(under:)`（`DocumentSession.swift:1699-1703`）**：当 `session.wasDeletedRemotely && session.hasUnsavedChanges` 时返回 `path` 阻断，不再直接 `discardAndCloseDocument()`，防止停用 iCloud、移动/改名/卸载父目录时静默丢稿；仅无未保存改动时直接放弃关闭。
    5. 顺带补齐 `AppModel.prepareGlobalReplace`（`L1878`）漏判的 `!session.wasDeletedRemotely`（与 `confirmGlobalReplace` `L1936` 对齐）。
- **问题 2（P1，新引入）**：异步保存离开期间新开或切换标签页，保存完成后误改写新标签页；且 `pendingTabClosures` 检查位置过晚可能导致关页关错新文稿。
  - 位置：`App/Sources/Model/AppModel.swift:2127`、`2131`、`2160`、`2164`、`2198`、`2233`、`2249`、`2264`、`2460-2531`、`2712-2722`（共 7 处外部调用点 + `L2477` 递归 `retry`）。
  - 根因：`leaveCurrentDocumentIfNeeded` 进入保存前记录了 `tabID`，但完成闭包 `navigate: () -> Void` 无参数，各调用点内部直接通过保存结束后的 `self.currentIndex` 改写标签页；同时 `guard !pendingTabClosures.contains(selectedID)` 放在了 `else { navigate(); return }` 之后，若某干净独立外部文稿正处于关闭队列，此时 `openFile(B)` 会绕过守卫覆写该标签页并随即被 `finishClosingTab` 误关；另 `tapBack`（`L2131`）与 `tapForward`（`L2164`）闭包内调用 `captureCurrentTabSnapshot()` 会误拍当前激活标签页。
  - 改法：
    1. 将 `guard !pendingTabClosures.contains(selectedID) else { return }` 移至 `leaveCurrentDocumentIfNeeded` 最前面（早于 `else { navigate(); return }`）。
    2. 收紧 `leaveCurrentDocumentIfNeeded` 签名，显式绑定 `(sourceTabID: UUID, expectedDocument: String)`；`retry` 闭包必须原样传回 `(sourceTabID, expectedDocument)` 而非重读 `selectedID` / `currentDocument`；保存完成后通过 `tabs.firstIndex(where: { $0.id == sourceTabID })` 定位源标签页并核对 `tabs[idx].documentPath == expectedDocument`（且未关闭）；若来源已失效，直接取消导航；将 `idx` 传给 `navigate` 闭包，彻底消除闭包内对 `self.currentIndex` 的直接写入。
    3. `tapBack` 与 `tapForward` 仅在 `tabs[idx].id == selectedID` 时调用 `captureCurrentTabSnapshot()`；`leaveCurrentDocumentIfNeeded` 弹 `pendingUnsavedClose` 前同步调用 `requestOverviewDismiss()`（与 `closeAfterSavingStandaloneTabs` 一致）。
    4. `closeAfterSavingStandaloneTabs` 在进入保存前同样记录每个 `tabID -> expectedDocument`，关闭前复核该标签页未被换稿。
- **回归测试**（写入 `App/Tests/DocumentSessionTests.swift`）：
  1. `testLeaveAfterMovingOutPromptsInsteadOfDiscarding`：打开 A（调 `win.documentSession(for: A)` 并等 `isLoaded`）、修改为 `"未保存的内容。"` → 外部将 A 移出工作区并调用 `handleExternalDocumentMove` → 同标签调用 `openFile(B)` → 等待后 `session.isClosed == false`、`currentDocument == A`、`pendingUnsavedClose != nil`，且旧路径未被写回复活；同时补测「无改动时可直接离开」、「普通关闭标签页 `closeTab` 同样拦截且确认放弃后不进入 `recentlyClosed`」、以及「`closeSessions(under:)` 对脏的 `wasDeletedRemotely` 返回阻断路径」。
  2. `testSwitchTabDuringSaveDoesNotOverwriteNewTab`：打开 A（取会话并等 `isLoaded`）、修改 `"新输入。"` → 调用 `openFile(B)`（触发异步保存）→ 立即 `newTab(page: .document(C), animated: false)` → 等 `isSavingBeforeClose` 结束 → 当前标签页仍为 C，第一个标签页更新为 B（A 不再覆写 C）；另补测「干净独立外部文稿正在 `closeTab` 期间调用 `openFile(B)` 不会覆写并误关 B」。

#### 1C. `CloudPreferencesSync`：显式阶段枚举、差异选择与换号自动关闭（Q5–Q6 已定）

- **问题（P1）**：首次同步等待期修改或清空收藏会被旧快照覆写/复活；切换 Apple ID 后旧账号待补种数据可能写入新账号或把基线置空引发全量覆盖；空 KVS 首台设备与冷启动状态缺乏持久化确认。
  - 位置：`App/Sources/Model/CloudPreferencesSync.swift:138-200`、`241-325`；`App/Sources/Model/AppModel.swift:404-421`、`442-447`、`579`、`706-714`、`875-879`、`1066-1088`、`1205`；设置页开关与提示弹窗。
  - 根因：
    1. 本地 KVS 缓存全空开启同步时，将当时收藏 A 存入 `pendingInitialFavorites`；首轮同步前用户改为 B，`pushICloudFavoritesIfNeeded` 未检查 `hasReceivedInitialCloudState`，直接写盘 B 却未更新 `pendingInitialFavorites`；随后收到只含偏好键的 `InitialSyncChange`（`changedKeys` 不含收藏键，`shouldCheckFavs == false` 导致 `remoteFavs == nil`），`else if` 分支又把旧快照 A 写回云端覆盖 B。
    2. 等待期内若用户取消全部收藏（`canonical.isEmpty`），`AppModel.swift:1084-1086` 因 `remoteCanonicalFavorites == nil` 直接 `return`，导致旧 `pendingInitialFavorites` 未清除并在首同步后复活。
    3. `handleExternalChange` 处理 `AccountChange` 时未清空 `pending*` 且**未提前 `return`**，会直接落入下方拉取与补种逻辑；同时 `SharedAppStore.handleICloudIdentityChange()` 挂在 `iCloudStateTask` 异步执行，可能晚于 KVS 的 `AccountChange` / `InitialSyncChange`；另若 `baselinePreferences` 被直接置为 `nil`，`pushPreferencesIfNeeded`（`L247`）会在下次编辑时跳过差分、把全部 14 个字段一次性写入新账号。
    4. 若等待期内先收到只含偏好键的 `ServerChange`，`hasReceivedInitialCloudState` 会提前置 `true` 却因 `remoteFavs == nil && reason != InitialSyncChange` 将 `pendingInitialFavorites` 永久孤立。
  - 改法（按 Q5–Q6，施工时同步更新 `docs/decisions.md:600` 的首次开启规则）：
    1. **显式阶段枚举**：将原有散落布尔位与可选属性收敛为 `.disabled` / `.awaitingInitialSync` / `.awaitingResolution(remotePreferences: [SyncedPreferenceField: SyncedPreferenceValue], remoteFavorites: [String]?)` / `.active(remoteCanonicalFavorites: [String]?)`。保留只读计算属性 `isEnabled`、`hasReceivedInitialCloudState`、`remoteCanonicalFavorites`（或同步更新 `AppModel.swift:404, 579, 875-879, 1205` 调用方）。
    2. **持久化「已首同步」标记**：按当前 Apple ID identity token 持久化 `hasCompletedInitialSync`（换号时清除）；后续冷启动若开关已开且该 token 已完成首同步，直接进入 `.active`，避免全默认且零收藏的设备重启后卡死或反复弹窗。
    3. **等待期（`.awaitingInitialSync`）**：严格不写盘，**不再缓存会过期的 `pendingInitialFavorites` / `pendingInitialSeedPreferences` 旧快照**。一旦收到云端状态（非空缓存、`InitialSyncChange` 或 `ServerChange` / `pullFromCloud` 读到非空键），忽略 `changedKeys` 过滤，读取完整 `cloudStore` 相关键（区分「通知未列出」与「云端确实无该键」），并与**当下最新本机快照**比对（根除改收藏覆写与清空收藏复活）。
    4. **超时回退（Q5）**：若开启后在超时窗口内（如 8–10 秒）仍既无非空 KVS 也未收到 `InitialSyncChange`，将开关回退为 `.disabled`（不写入 KVS），提示无法确认云端状态并提供**「重试」**按钮。（注：须在真机用全新 Apple ID 核实 iOS 27 是否对真正空云端触发 `InitialSyncChange`；若确认不触发，再在同一超时提示中补充「云端为空，以本机开始同步」入口，避免全新空账号无法开启。）
    5. **差异选择（`.awaitingResolution`，Q5）**：
       - 云端与当前本机完全一致：记录当前 Apple ID 已完成首同步，直接切入 `.active`（不弹窗）。
       - 存在差异：弹窗让用户选择「以云端为准」「以本机为准」或「取消」：
         - **以本机为准**：将本机**全部 14 项**偏好字段（不能只写非默认项，否则本机默认值盖不掉云端非默认值）与当前本机规范 iCloud 收藏写入 KVS，重置 `baselinePreferences` 为当前本机快照，标记已首同步并进入 `.active`。
         - **以云端为准**：用云端已有键覆盖本机偏好（云端缺失的键恢复默认值，避免残留旧非默认设置），用云端收藏替换本机 iCloud 收藏（保留本机/外部工作区收藏），更新 `baselinePreferences`，标记已首同步并进入 `.active`。
         - **取消**：回退开关为 `.disabled`，不写入 KVS。
    6. **换号自动关闭（Q6）**：收到 `AccountChange` 时，清除持久化的 `hasCompletedInitialSync` token、清空 `unresolvedRemoteICloudFavorites` / `unresolvedRemoteFirstSeen`，并将 `baselinePreferences` 重设为**当前本机快照（严禁置 `nil`）**。
       - 若原先为 `.disabled`：保持 `.disabled` 并立即 `return`。
       - 若原先已启用（`.awaitingInitialSync` / `.awaitingResolution` / `.active`）：自动切回 `.disabled`（写回 `UserDefaults`）、**立即 `return`**（绝不落入下方拉取/补种），并写入持久化一次性提示标记（如 `mdmde_pendingAccountChangedSyncNotice_v1`），在**下次打开 App（或当前已在前台）时提示一次**「检测到Apple账号已切换，已自动关闭设置与个人收藏同步。」后清除标记。
- **回归测试**（写入 `App/Tests/ICloudSyncTests.swift`，**并同步更新既有 4 条依赖旧立即写入/自动合并语义的单测**：`testPreferencesPerDeviceFamilyAndICloudFavoritesSyncAcrossDevices` `L260-342`、`testICloudAutoSeedDisableEvictAndDefaultCreateLocation` `L963-1064`、`testFirstEnableKVSSyncUnionsFavoritesAndSeedsNonDefaultPreferences` `L1144-1182`、`testKVSSyncDefersInitialSeedWhenCloudCacheIsEmptyUntilInitialSyncChange` `L1257-1295`）：
  1. `testEditOrClearFavoritesDuringAwaitUsesLatestLiveSnapshot`：空 `InMemoryCloudKVStore`、本地收藏 `[A]` 开启同步 → 先改为 `[B]`、再断言清空为 `[]` 时均未提前写入 KVS → 发送只含 `themeRaw` 键的 `InitialSyncChange` → 断言进入 `.awaitingResolution` 时的本地比对基线是最新值（不会被旧快照 `[A]` 覆盖或复活）。
  2. `testInitialSyncTimeoutRollsBackToDisabled`：空 KVS 开启同步后触发超时 → 开关回退 `.disabled`、KVS 未被写入、暴露重试触发状态。
  3. `testInitialSyncResolutionLocalCloudAndCancel`：分别验证「以本机为准」（含本机默认值覆盖云端非默认值）、「以云端为准」（含缺失键复位默认、保留本机工作区收藏）、「取消」（回退关闭且不写 KVS），以及已首同步 token 持久化后冷启动直接进入 `.active`。
  4. `testAccountChangeAutoDisablesAndDoesNotLeakThroughSharedAppStore`：经 `SharedAppStore` 端到端构造（含旧账号 `favorites`），分别在 `.awaitingInitialSync` 与 `.active` 下发送 `AccountChange`（含空 `changedKeys` 与非空 `changedKeys`）→ 开关自动关闭、写入一次性提示标记、不落入下方写入、不泄漏旧收藏；在 `.disabled` 下收到 `AccountChange` 不产生误提示；重新开启后修改单个字段不会因基线为 `nil` 全量写入 14 个键。

#### 1D. 文件名、附件与备份名校验恢复 ZWJ / Cf 支持（Q7 已定）

- **问题（P1/P2，新引入）**：`CharacterSet.controlCharacters` 在 Foundation 中包含 Unicode 一般类别 Cc **和 Cf**，误拦 `U+200D`（ZWJ）、`U+200C`（ZWNJ）、`U+00AD`（软连字符），导致含 `👨‍💻`、`🏳️‍🌈` 等组合表情或波斯文/印地文零宽字符的文件名/附件文件夹名被拒，已有此类附件目录配置静默退回 `assets`，粘贴附件名与冲突备份设备名中的 ZWJ 也会被静默剥除。
- **位置（全仓共 4 处）**：
  - `Packages/MarkdownCore/Sources/MarkdownCore/FileTreeRules.swift:161-170`
  - `Packages/MarkdownCore/Sources/MarkdownCore/AssetFolderRules.swift:37-49`
  - `Packages/MarkdownCore/Sources/MarkdownCore/AttachmentMarkup.swift:73`
  - `App/Sources/Model/DocumentSession.swift:1220`
- **改法（按 Q7）**：
  1. 在 `MarkdownCore` 中抽一个 **`public`** 辅助函数（如 `isDisallowedControlScalar`——必须为 `public` 才能供 `App` 侧 `DocumentSession` 调用），仅拦截 Cc 控制字符（`scalar.properties.generalCategory == .control`，等价于 `scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)`）以及 `CharacterSet.newlines`，放行全部 `Cf`（与 APFS / Finder 一致，有意不额外拦截 Bidi 双向控制符与纯零宽名）。
  2. 将上述 4 处统一改为调用该辅助函数。
- **回归测试**（写入 `Packages/MarkdownCore/Tests/`）：覆盖 `👨‍💻周报.md`、`🏳️‍🌈.md`、含 `U+200C` 的文件名、附件目录名与 `AttachmentMarkup.sanitized("👨‍💻.png")` 通过；将 `\0`、`\u{0007}`、`\u{001F}`、`\u{007F}`、`\u{0085}`、`\u{009F}`、`\n`、`\r`、`\u{2028}` **置于文件名中间**（如 `"a\u{0085}b.md"`，避免被 `trimmingCharacters(in: .whitespacesAndNewlines)` 提前裁掉而掩盖测试）断言仍被拒绝。

#### 1E. iPad 边栏文件树改名与左滑删除 `UICollectionView` 崩溃

- **结论（2026-12-15 夜，已修复，`934de77`）**：下面「首要嫌疑」成立。
  - **根因**：`.swipeActions` 里的按钮带 `role: .destructive` 时，SwiftUI 认定动作会当场删掉这一行的数据，在调用动作**之前**先对底下的 `UICollectionView` 做一次删行的批量更新（`UISwipeOccurrence` → `UIContextualAction` 的处理闭包 → `UICollectionViewListCoordinatorBase.destructiveAction(collectionView:indexPath:useOnDelete:)` → `performBatchUpdates`）。我们的动作只是弹确认框，数据没变，集合视图就比 SwiftUI 的数据少一行：确认框开着时同一节末尾那一行不见了；确认后真的删掉这一行，抛 `NSInternalInconsistencyException`（「更新前 6 行、更新后 6 行、删 1 行」）。详见 `docs/pitfalls.md`「导航栏、列表、菜单与玻璃」。
  - **修复**：`FileTreeView.swift` 里六处左滑「删除」「移除」改用 `ConfirmedDeleteSwipeButton`（普通 `Button` 加 `.tint(.red)`，样子不变）。长按菜单里的 `.destructive` 只管颜色，没动。下面线索 2、3 提到的嵌套 `.id(path)` 和 `applyScanSnapshot` 的中间态都没有动：去掉角色后同样的结构 5 轮全过，这次崩溃不是它们引起的。（2026-12-16 补：重新扫描时 `workspaces` 先于文件索引换上的那一段，3E-2 去掉了，见 3E 小节。）
  - **用例**：`testRenameRightAfterCreateKeepsLatestText` 按下面「建议的下一步顺序」第 1 条改完（清空输入框不靠光标落点、文件名断言用「等于」、收尾不再静默跳过、确认删除后等这一行消失），另加一条「确认框开着时列表行数不变」的断言。清空输入框没有用 `⌘A`：模拟器切到屏幕键盘以后带修饰键的按键到不了输入框（同一次连跑第 1 轮管用、后 4 轮不管用），改成点输入框最右边再连按删除键，读回来确认清空。
  - **对照实验**（都在 `iPad Pro 13-inch (M5)`、iOS 27.3 模拟器，独立包标识；探针和临时副本没有入库）：
    - 旧实现加日志探针（给 `performBatchUpdates`、`reloadData` 挂日志）：5 轮全崩，每轮都能看到动作之前那次删行，之后没有别的更新，确认时再删一行就抛异常。
    - 同一个探针构建换成修复后的 `FileTreeView`：5 轮全过，动作之前那次删行没有了。
    - 旧实现（无探针）配修好的用例：3 轮都在行数断言处失败，截图里末尾一行确实不见；把这条断言改成只记录后 5 轮全崩，每轮都点了两次「删除」。
    - 修复后的仓库：iPad 5 轮全过、每轮点两次「删除」、无新增 `.ips`；`iPhone 13 mini` 2 轮全过。
    - 另用一条不入库的临时用例看了左滑按钮在两台模拟器横竖屏的样子，并核对点「取消」后行数不变、被滑的那一行还在。
  - **没查明的**：同一份旧代码配早先那版用例（滑动前、确认框开着时都不数行数）时，约 15 轮只崩 1 次，有几轮确认框弹出时行数又对上了，怎么对上的不知道。下面旧记录里两条没查明的也还是没查明：14:41–14:45 那 5 轮为什么走得到删除；`App animations complete notification not received` 在修好用例后的近 50 轮里没有再出现。iPhone 上旧实现会不会也少一行，没有单独查。
  - **没有覆盖到的**：外部文件夹和单独打开的文件的「移除」、应用内根文件夹的「删除」没有单独点过（用的是同一个按钮）；iPhone Duo 没有看；真机未验证。
  - 当晚新增的崩溃报告都来自旧实现或带探针的构建：`MDMdE-2026-12-15-191443.ips`、`194126`、`194212`、`194614`、`194700`、`194745`、`200700`、`200747`、`200833`（共 9 份）。修复后的构建从 20:11 起运行，之后没有新增。
- **问题（P0，崩溃 `SIGABRT`，历史遗留未解决）**：iPad 模拟器运行 `MDMdEUITests/MDMdERegressionTests/testRenameRightAfterCreateKeepsLatestText` 时频繁崩溃（2026-12-13 `v0.2.11 (28)` 留有 4 份同类 `.ips`；2026-12-15 07:10 / 07:23 在 `v0.3.2 (35)` 的 `iPad Pro 13-inch (M5)` 上又发生 2 次；2026-12-15 升级 Xcode 27.3 后在 `iPad Pro 13-inch (M5)`（iOS 27.3 / 24C64）上连跑 5 轮 **5/5 必现崩溃**）。
  - 崩溃报告（本机）：`~/Library/Logs/DiagnosticReports/MDMdE-2026-12-13-180047.ips`、`182539.ips`、`182720.ips`、`182812.ips`（共 4 份，`v0.2.11 (28)`）、`MDMdE-2026-12-15-071011.ips`、`MDMdE-2026-12-15-072304.ips`（`v0.3.2 (35)`），以及 2026-12-15 iOS 27.3（24C64）的 `MDMdE-2026-12-15-144150.ips`–`144501.ips`（共 5 份，`v0.3.2 (36)`，独立包标识 `io.github.mr-drinking.mdmde.probe`）。
  - 调用栈：均在 `-[UICollectionView _Bug_Detected_In_Client_Of_UICollectionView_Invalid_Number_Of_Items_In_Section:]` ← `UpdateCoalescingCollectionView.performBatchUpdates` ← `UICollectionViewListCoordinatorBase.performUpdates` ← `UICollectionViewListCoordinatorBase.update(_:to:transaction:performDiff:)` 崩溃（外层入口分别为 `ViewGraphHostUpdate.dispatchImmediately` 或 `NSRunLoop.flushObservers()`，如 `182539`/`182812`/`071011`）。
  - 注：构建 35 → 36（`1ab628a`）未改动 `refreshFileIndex` / `applyScanSnapshot` 与列表树结构；此前复核仅跑了 iPhone 13 mini，未覆盖 iPad。
  - **2026-12-15 iOS 27.3 实测线索**：5 轮崩溃的时间戳全部紧跟在用例末尾清理阶段**两次点击「删除」（左滑删除 → 弹窗确认）后约 0.6 秒的 `Tear Down` 处**，而非改名步骤本身；排查 1E 时需重点核查左滑删除的回调与批量更新路径。
- **重点排查位置与代码线索（待结合上述删除触发点定位根因）**：
  1. **首要嫌疑 — `.swipeActions` 中的 `role: .destructive`**（`App/Sources/UI/FileTreeView.swift:254`、`298`、`302`、`368`、`424`、`428`）：`Button("删除", ..., role: .destructive)` 会让 UIKit 的 `UIContextualAction` 在弹窗确认**之前**就触发乐观删行动画，与随后 `confirmDelete` 异步真正删项（或用户取消）及 `.id(path)` 叠加时极易触发 `Invalid_Number_Of_Items_In_Section`。需要走确认弹窗的删除/移除按钮优先改为普通 `Button` + `.tint(.red)` 实测对比。
  2. `App/Sources/UI/FileTreeView.swift:51-125`、`250-418`：`List(selection:)`（`.listStyle(.sidebar)`）下嵌套 `Section` → `ForEach` → `DisclosureGroup` → 递归 `TreeRowsView` → `ForEach`，且行视图又额外挂了 `.id(path)`（`RootWorkspaceRow` 外层 `ForEach` 用 `WorkspaceRecord.id`（`UUID`），内层又 `.id(path)`；`FileTreeFileRow` 同时挂了 `id: \.self`、`.tag(Optional(path))` 与 `.id(path)`）。
  3. `App/Sources/Model/AppModel.swift:3440-3452`、`3577-3602` 与 `App/Sources/Model/WorkspaceStore.swift:2018-2073`：`applyScanSnapshot` 在同一同步主线程 turn 内写 7 个 `@Observable` 属性 + 1 个 `@ObservationIgnored`（`normalizedKeyByLogicalPath`，`L268`），`rebuildFolderDownloadSummary()` 另写 2 个，SwiftUI 本身会合并单 turn 事务；**真正的中间态分裂**是 `syncAppDocumentsAndCombineWorkspaces`（`L2047`）在 `await Task.detached` 之前先改 `workspaces`（此时 `files`/`childPaths` 仍是旧快照），以及 `confirmDelete` 跨越多次 `await` 后再由 `broadcastDeletedPrefix` 改 `currentDocument` / `favorites` / `recent` / `expanded`。
  4. `App/UITests/MDMdERegressionTests.swift:488` 点完确认「删除」后未等 `cleanup.waitForNonExistence` 就立刻退出进入 `Tear Down`；修复时应补齐等待删除完成的断言（属于补全断言，并非 `sleep` 绕过）。若最终发现只能靠额外 `sleep` 绕开崩溃，**先回来向作者说明，不要闷头补偿**。
- **排查与验收要求**：
  - 本机升级 Xcode 27.3 后仅保留 **iOS 27.3（24C64）** 运行时（原 iOS 27.2 运行时已移除；`xcrun simctl list devices available` 已包含 `iPad Pro 13-inch (M5)`、`iPad Pro 11-inch (M5)` 与 `iPhone 13 mini`；另存在 2 台重名 `iPhone 18 Pro Max`，若指定该机型建议改用 UDID）；测试时通过临时 `-xcconfig` 指定独立 `PRODUCT_BUNDLE_IDENTIFIER`（如 `PRODUCT_BUNDLE_IDENTIFIER = $(TEST_ID_$(TARGET_NAME))`，定义 `TEST_ID_MDMdE`、`TEST_ID_MDMdEUITests`、`TEST_ID_MDMdEModelTests`），避免覆盖模拟器上已安装的 App。
  - 修复后在 iPad 模拟器上对 `MDMdEUITests/MDMdERegressionTests/testRenameRightAfterCreateKeepsLatestText` 执行 **`-test-iterations 5`** 全部通过且无新增 `.ips` 崩溃报告，同时在 `iPhone 13 mini` 上也照常通过。
  - 根因确认后同步把系统/SwiftUI 坑位写入 `docs/pitfalls.md`「导航栏、列表、菜单与玻璃」一节。
- **2026-12-15 晚排查记录（修复之前的过程，留作参考；结论见本小节开头）**：
  - **现象变了，但不是修好了。** 1A–1D 落地后在 `iPad Pro 13-inch (M5)`（iOS 27.3）上跑这条用例：单跑 1 轮、连跑的前 2 轮都通过，没有新的 `.ips`。看日志，这 3 轮都**没有走到「删除」**：收尾时 `cleanup.exists` 为真、`cleanup.isHittable` 为假，`app.swipeUp()` 六次后放弃，直接进了 `Tear Down`。崩溃原先出在两次点「删除」之后，所以现在只是没触发，不能当成已解决。
  - **为什么点不到**（前一半有证据，后一半是推测）：
    - 有证据的：用例里的 `clearAndType`（`MDMdERegressionTests.swift` 末尾）先 `tap()` 输入框、再按 `value.count` 次删除键。iPad 的改名弹框里，这一下把光标放在了「.」和「md」之间，删除键只删掉光标左边的字，剩下 `md`，新名字接在它前面：这 3 轮改出来的文件都叫 `改名回归NNNNN新.mdmd`（在模拟器里测试 App 的 `Documents/斟酌笔记/` 下看到的，已清掉）。断言写的是 `label CONTAINS "…新.md"`，照样匹配得上，用例自己发现不了。
    - 推测、未验证的：`.mdmd` 不在 `WorkspaceStore.isEditableTextFile` 认的扩展名里，`openFile` 对这类文件走 QuickLook 全屏预览，预览盖住边栏，所以后面的单元格点不到。没有截图证实这一步。
    - 没查明的：14:41–14:45 那 5 轮（构建 36，同一台模拟器）走到了删除并崩溃，而测试代码没变。当时改出来的名字是不是正常的 `.md`、两次为什么不一样，不知道。
  - **另一个没查明的现象**：连跑第 3 轮在编辑器里输入 `RENAME_OK` 之后，XCUITest 每一步都报 `App animations complete notification not received`，各等满 60 秒。对 App 进程采样，主线程空闲、CPU 占用 0%，不是代码在空转，像是有个一直不结束的动画；这一轮被手动中止。4 轮里只出现这 1 次，没有找到复现条件。
  - **建议的下一步顺序**：
    1. 先把用例修到真的会走到删除：`clearAndType` 换成不依赖光标落点的清空方式，断言改名后的文件名**等于** `…新.md`（不用 `CONTAINS`）；收尾那段把 `if cleanup.exists && cleanup.isHittable` 的静默跳过改成断言；点完确认「删除」后加 `XCTAssertTrue(cleanup.waitForNonExistence(timeout:))`（上面第 4 条线索原本就要求）。
    2. 用例能稳定走到删除以后，再在 iPad 上连跑 5 轮确认崩溃还在不在；还在就按首要嫌疑（`.swipeActions` 里要走确认弹框的 `role: .destructive`）做对照实验。
    3. 排查时不要直接删掉 `RootWorkspaceRow` 上的 `.id(path)`：`fileList` 里的 `proxy.scrollTo(target, anchor: .center)` 拿逻辑路径当标识，外层 `ForEach(groupWorkspaces)` 的标识却是 `WorkspaceRecord.id`（`UUID`），删掉以后 `revealTarget` 滚不到根文件夹（审计提醒，已对照源码核对）。
  - 上面第 3 条线索里 `AppModel.swift` 的两个行号区间是基线上的，现在对应 `rename(path:to:)` 和 `confirmDelete(_:)`，按名字找。
  - 排查用的是临时 `Testing.xcconfig`（独立包标识 `io.github.mr-drinking.mdmde.probe`）。卡住的那次连跑已手动结束，模拟器里当天留下的 4 个测试文稿已删除。

---

### 阶段 2：预览、交互、边界与工程脚本收尾（P2 / P3）

#### 2A. 预览管线：标题锚点与 Mermaid 主题切换

- **结论（2026-12-15，已完成，`9524c4e`）**：下面的改动都做了，详见 `docs/decisions.md` ADR-003「2026-12-15 补」和 `docs/pitfalls.md`「预览与语言服务」。施工时定下、和下文写法不同或多出来的几处：
  - **桥接脚本不再滚动**：没有照「两处同步更新」在桥接脚本里内联一份解析逻辑，也没有照审计建议让 `preview.js` 在 App 里跳过滚动；而是反过来，桥接脚本对 `#` 链接只拦默认行为，解析和滚动只在 `preview.js`（`.page` 世界）做。同一次点击两个世界的监听都会收到，这样规则只维护一份，也正是 `verify.mjs` 测的那一份。
  - **多出来的解析规则**：带前缀的标题大小写不同也算（`#Links` 找得到 `user-content-links`）；找不到目标时空锚点和 `#top` 回到页首（同浏览器的默认行为，原先接管以后这两种点了没反应）；标题里的公式按源码算进 slug（`# 质能 $E=mc^2$` → `质能-emc2`，照 GitHub 推断，未在 GitHub 上核对）。slug 不去首尾空格（同 `github-slugger`，`# 🚀 Features` → `-features`）。
  - **Mermaid 的「轮」**：`mermaidGeneration` 在每一轮开始时（`startMermaidRender`）递增，不由 `render()` 提前取号。审计问的「由谁收尾」：`render()` 等最新一轮（可能是切深浅色另开的那一轮）画完，再上报 `rendered`（图数照常）和做第二次 `scrollToLine`。缓存里存的是原始 SVG，按本任务主题画出来的结果即使这一轮已作废也先存起来，键和内容一致。
  - **没覆盖到的**：App 里真的在 Mermaid 画到一半切深浅色没有在模拟器上做（只在 Playwright WebKit 里测）；iPad 和横屏没有点过锚点；真机未验证（第六节「编辑器、输入法与预览」第 3 条）。语言服务的 slug 规则和预览还有差别，留到阶段 5 接入时处理（见阶段 5「链接语言服务接入」）。
- **位置**：`spikes/02-preview-web/src/preview.js:289-313`、`609-710`、`816-840`；`App/Sources/Preview/PreviewWebView.swift:968-989`（及 `public/index.html`、`test/verify.mjs`）。
- **改动**：
  1. **标题锚点去重与命名空间隔离**：
     - 改用 `usedIds = new Set()` 记录最终已分配 ID，采用 GitHub 的 `user-content-<slug>` 前缀方案，避免 `# a`、`# a-1`、`# a` 生成两个 `a-1`，避免 `# content` 与 `<article id="content">` 撞名，同时绕过 DOMPurify `SANITIZE_DOM` 对 `Links`、`Images`、`Name`、`content` 等 `id` 的剥离而不引入 DOM Clobbering 风险。
     - **双 `click` 监听同步更新与去重**：`WKWebView` 内 `PreviewWebView.swift:968-989`（`.defaultClient` 捕获阶段）和 `preview.js:816-840`（`.page` 冒泡阶段）都会拦截 `#` 点击且未停止传播，两处必须同步更新（并在原生预览内避免重复调用 `window.scrollTo`）。
     - 解析顺序：先查 `document.getElementById('user-content-' + id)`，再在 **`#content` 内部**回退查找 `[id]` / `[name]`，确保脚注（`fn1` / `fnref1`）与原始 HTML 锚点继续可用且 `#content` 绝不会命中 `<article id="content">`。在 `window.MDPreview` 上新增 `scrollToAnchor(rawId)` 供测试与桥接调用（目前无此接口）。
     - 对齐 GitHub（`github-slugger`）常见 slugify 规则并写死用例期望：空格逐个替换为 `-` 而非合并（`# Q & A` → `q--a`、`# 第一章 · 总论` → `第一章--总论`），仅将 ASCII 空格转 `-`（注意 JS 的 `\s` 会匹配全角空格 `\u{3000}`），保留组合音标字符 `\p{M}`。
  2. **Mermaid 主题切换防缓存污染与防打断公式**：
     - **必须**同时做两件事（**不要**在 `darkSchemeQuery` 中递增 `renderGeneration`：它会中途取消 `renderMath()`、永久断开长文屏外公式的 `mathObserver`（`L534`），并导致 `render()` 返回 `null` 而漏发 `rendered` 消息与 `remoteMediaCount` / 首次 `scrollToLine`）：
       - 引入独立的 `mermaidGeneration` 计数器（`render()` 与 `darkSchemeQuery` 均递增它）。
       - 将 `mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme })` 移入 `enqueueMermaidRender` 的串行渲染队列内部（每次 `mermaid.render` 前先检查 `mmdGen === mermaidGeneration && gen === renderGeneration && block.isConnected`，再按当前任务的 `theme` 初始化）。
     - 顺手在 `renderSingleMermaidBlock` 的 `catch` 分支（`L639-642`）补上代际校验、将 `mermaidObserver` 捕获为局部常量 `const observer = new IntersectionObserver(...)`（同 `mathObserver`），并在写入 DOM 前复核 `block.isConnected`。
  3. **重建与测试**：
     - 重新运行 `cd spikes/02-preview-web && node build.mjs`。
     - 同步更新 `test/verify.mjs:336` 原有标题 ID 断言（匹配 `user-content-` 前缀），并补入回归断言：`# a` / `# a-1` / `# a` / `# content` / `# Links` / `# Images` / `# Name` / `# 中文` / `# 中文` 全部 `id` 唯一、不与 `<article id="content">` 撞名、且通过 `scrollToAnchor` 能命中对应 `<h1>`；验证脚注 `#fn1` / `#fnref1` 仍可跳转；补充 Mermaid 渲染途中切换主题不产生串色缓存键、且不断开 `mathObserver` 的验证。
- **审计补充（2026-12-15，施工前先看）**：
  - （已核对）桥接脚本拿不到 `window.MDPreview`：`PreviewWebView.clientBridgeScript` 注入在 `WKContentWorld.defaultClient`，`window.MDPreview` 挂在 `.page` 世界（`preview.js` 末尾），两边的全局对象互相看不见。上面要加的 `scrollToAnchor(rawId)` 只有 `.page` 里的代码和 Swift 侧的 `evaluateJavaScript(…, in: .page)` 调得到；桥接脚本里要么照 `topLine()` / `topOf()` 的做法内联同一套解析逻辑，要么用 DOM 事件转一道。
  - （未核对，审计的建议）`preview.js` 的 `click` 监听里，`isInNativeWebView && !hasDirectHandler` 时保留 `preventDefault()`、跳过 `window.scrollTo`，就不必依赖跨内容世界的 `stopPropagation()`。
  - （事实已核对，结论未验证）`render()` 是先 `await renderMath(root, gen)` 再调 `renderMermaid(root, gen)`。公式渲染期间如果切了深浅色，`render()` 入口处取的那份 Mermaid 代际就过期了，随后那次 `renderMermaid` 会被当成过期的丢掉。做「独立的 `mermaidGeneration`」时让 `renderMermaid` 自己在入口递增并取号，不要由 `render()` 提前取；还要想清楚这种时候 `render()` 上报的 `rendered`（`diagrams` 计数）和第二次 `scrollToLine` 由谁收尾。

#### 2B. 编辑器、界面与文件入口小修

- **结论（2026-12-16，已完成，`bf22e71`）**：下面七项都做了，详见 `docs/decisions.md` ADR-007、ADR-003 的「2026-12-16 补」和 `docs/pitfalls.md`（剪贴板、拖放与文件；布局与尺寸；导航栏、列表、菜单与玻璃；Swift 与系统接口）。施工时定下、和下文写法不同或多出来的几处：
  - **文件树高亮（Q1）**：高亮是 `WindowModel.fileTreeHighlight`，`List(selection:)` 绑它；回车是列表上的 `.onKeyPress(.return)`，交给 `WindowModel.openFileTreeHighlight()`，没有高亮或高亮的不是文件时放行；列表自己清空选中时高亮不跟着清（同改前的绑定）。点按行（外面那层 `Button`）先设高亮再打开，打开图片、PDF 时高亮也跟过去；当前文稿变了（打开别的、切标签页、改名、删除）高亮回到当前文稿；「已选中」的无障碍特征跟着高亮走。文稿行显式 `.selectionDisabled(false)`：文件夹行上的 `.selectionDisabled(true)` 会连带让里面的文稿行选不中、不画选中底色，方向键也进不了文件夹（2B 收尾补修 `555b2bb`）。**作者定（2026-12-16）**：方向键移开高亮以后焦点离开列表，高亮留在原处，不自动回到当前文稿（同「文件」App 的边栏），下次当前文稿变了再回来。
    方向键和回车在模拟器上测不了：UI 测试把键盘焦点移不进边栏，托管列表后手动触发选中或请求焦点，SwiftUI 的选中绑定都不跟（`docs/pitfalls.md`「导航栏、列表、菜单与玻璃」）。原先计划里的 UI 用例因此去掉，改成托管 `FileTreePanel` 的 `FileTreeHighlightTests`，只测「列表的选中跟着高亮走」「回车的动作打开高亮的那一篇」。它在旧视图上失败，失败在新加的高亮上，不算复现了「方向键连开标签页」本身。按键行为在第六节真机清单里。
  - **横屏小胶囊**：没有改看得见的尺寸，也没有挪胶囊，只给透明点按层加 `.offset(y:)`。`TopChromeMorph` 加的是 `barHeight`（顶栏此刻的高度，过渡帧也按它算），不是计划写的 `collapsedBarHeight`；几何收在 `MarkdownCore.TopChromeHitArea`，单测覆盖竖屏不动、横屏 `[5, 49]`、大字号和窄窗 `[7, 51]`、兜底 `[0, 44]`、过渡帧，以及顶栏比点按层还矮时保下沿。UI 用例补了横屏 `dy = 0.95`、`0.05` 和竖屏的同样两点，旧实现上横屏 `dy = 0.95` 失败。
  - **系统交来的文件**：`ExternalDocumentRules.isCopyInsideContainer` 去掉，换成 `isHandedOverCopy(filePath:inboxPath:temporaryPath:isInsideKnownWorkspace:)`，路径按「严格在里面」比（`Inbox 2` 这类同前缀的文件夹不算），它的用例跟着改写。
  - **代码块尾部伸长**：没有用 `min(oldEnd, newEnd)` 一个式子：缩短时边界是新的末尾，伸长时要编辑前的末尾在编辑点之前（不在的话旧末行本来就在重绘范围里），边界取映射后的旧末尾，各退 1 个码元重绘旧末行。单测补了未闭合围栏、未闭合公式块、缩进代码块隔着空行续写三种，旧实现上都失败。
  - **预览按会话判断**：`GFMPreviewWebView` 带 `documentIdentity`，截图、滚动闭包里的守卫也按会话比；`initialLine` 改成闭包，协调器用到时才取 `DocumentSession.previewStartLine(for:)`（这个窗口在仅预览里滚到的行 → 已经载入的编辑器此刻的顶行 → 记下的顶行），不读会新建编辑器的 `editorController`。跨目录移动时基地址从用过的值换成别的，保留阅读位置重排一次。**当时没修的空档**（3E-6 第 3 件已修，`e3a3f25`）：外部改名、移动以后到会话迁移完成之间（要等重扫工作区），标签页按旧路径取不到会话，文稿页闪一下、预览整个重建，阅读位置靠会话记着不丢。3E-6 第 3 件让会话记下搬走之前的地址，这一小段里按旧路径照样取得到会话，文稿页不闪、预览不重建（`docs/pitfalls.md` 那一条跟着改了）。
  - **拆除补发**：照写。`FindModule` 记下最近一次报告的会话状态，只在还开着时补发「结束」；`FormatBarModule` 先断开 `onWindowChange`，格式栏还在窗口里才补发「收起」。
  - **冲突处理**：写块里按字节比（`MarkdownCore.ConflictOverwriteCheck`），磁盘变了、原来没有现在有了、原来有现在没了都不写，提示重新选择；读不出来另有提示。没有删 revert 之后那一句：revert 读到的内容由冲突处理自己截下来（`revertCapturingContents()`），会话没关、原件没在别处被删就用它，读不成才用写之前的那一版。三种处理的前置条件统一（`canStartConflictResolution`），等过读写以后、写盘之前再查一次。「保留我的版本」没有另加字节复核，靠保存前按修改时间的磁盘比对。为了能在模拟器上测「选用版本」，`resolveConflict(using:)` 拆出可以注入「换进原件」动作的内层函数：拿 `NSFileVersion.currentVersionOfItem` 去 `replaceItem` 会抛 Objective-C 异常，模拟器上也造不出真的冲突版本。
  - **没覆盖到的**：方向键与回车、横屏小胶囊的点按手感、未闭合围栏的圆角、外部改名时预览的观感、双真机冲突都要真机验收（第六节）；Duo 没有看。
- **外接键盘文件树方向键（Q1 已定）**：`App/Sources/UI/FileTreeView.swift:53-62`、`418`。改为**仅移动选中高亮，按回车打开**，避免按方向键连开新标签页或误弹图片/PDF 全屏预览（注意保持点击与 VoiceOver 打开正常）；拆分高亮路径与 `model.currentDocument` 后，需协调 `L418` `.accessibilityAddTraits(isCurrent ? .isSelected : [])` 的双重选中冲突，在切标签/改名/删除时同步高亮，并确保回车监听不拦截命名弹窗与地址栏输入（注意与阶段 1E 同改 `FileTreeView.swift`）。
- **收起态顶栏小胶囊横屏点按区下沿溢出（残留，需重跑复核）**：
  - 现状：原 iPhone 13 mini 竖屏 `testScrollChromeRestoresAfterRotationAndForeground` 失败已在 `13e922d`（2026-12-13）修复（把 44pt 透明点按层与无障碍节点独立到 `.glassEffect` 与长按菜单外层；竖屏 `firstRowMidY = 22`、`collapsedHeight = 44`，点按区 `[0, 44]` 完全落在 `.safeAreaBar(edge: .top)` 内）。
  - 残留（代码推导，未在模拟器实测）：`App/Sources/UI/WorkspaceShell.swift:1261` 横屏（`verticalSizeClass == .compact`）有 `.padding(.top, 10)` 且 `WideTopBar` `barHeight = 40`，故 `firstRowMidY = 30`；`App/Sources/UI/ScrollChrome.swift:257-263` 算出 `collapsedTop = 15`、`collapsedHeight = max(44, 15 + 30 + 4) = 49`（超大字号 `pillHeight = 34` 时 `51`）；而 `App/Sources/UI/AddressBarView.swift:181-190` 的 44pt 点按区以 `y = 30` 对称居中，落在 `[8, 52]`——**下沿超出顶栏 3pt**（大字号超出 1pt，`dy = 0.95` 落在 `49.8pt > 49pt`）。另 `CompactTopBar` 在紧凑高度且宽度 `< 560pt`（如窄窗/iPhone Duo）下 `firstRowMidY = 32`、`collapsedHeight = 51`，点按区 `[10, 54]` 同样溢出 3pt；`firstRowMidY == 0` 兜底分支在竖屏会向上溢出到 `[-5, 39]`（横屏 `[1, 45]`）。
  - 改法原则：**优先不改变看得见的尺寸**——在 `TopChromeMorph`（`ScrollChrome.swift:177`，当前 `collapsedHeight` 传的是**胶囊高度** 30–34pt）新增 `collapsedBarHeight` 透传收起后顶栏高度（44–51pt），由 `AddressCapsule` 将 44pt 透明点按热区统一夹紧在 `[0, collapsedBarHeight]` 内（横屏变为 `[5, 49]`，同时修复 `CompactTopBar` 紧凑高度与 `firstRowMidY == 0` 兜底）。若夹紧后发现向上伸出的 5pt 被外层裁切或必须调高 `collapsedHeight`（如 49 → 52pt）等可见尺寸，**动前先向作者确认**。同步更新 `AddressBarView.swift:180` 与 `testScrollChromeRestoresAfterRotationAndForeground` 第 281 行「约 28pt」的过期注释。
  - 验证：在 `iPhone 13 mini` 模拟器（本机 iOS 27.3 已存在）上重跑 `testScrollChromeRestoresAfterRotationAndForeground`（`13e922d` 之后未经构建 36 复跑），补充横屏收起后同时点小胶囊上沿（`dy = 0.05`）与下沿（`dy = 0.95`）的断言，并加 `defer { XCUIDevice.shared.orientation = .portrait }` 避免污染后续用例。
- **收紧 `receiveIncomingFile` 接管范围**：`App/Sources/Model/WorkspaceStore.swift:489-500`。将条件从「沙盒内且不在 `Documents/` 或在 `Inbox`」收紧为 **`isInInbox || (isInTempDir && !isInsideKnownWorkspace)`**（仅接管 `Documents/Inbox` 与 `NSTemporaryDirectory()` 的规范路径；**必须保留 `!isInsideKnownWorkspace`**，否则 `WorkspaceStoreTests.swift:611-621` 等将 `documentsDirectoryURL` 建在 `URL.temporaryDirectory` 下的测试会把 `.gitignore` 误挪进「外部文稿」）。不再把 `Library/Caches` 等无关目录文件挪进「外部文稿」；核对 `ExternalDocumentRules.isCopyInsideContainer`（`WorkspaceLogic.swift:954`）是否保留复用或清理。同步更新注释与测试（`testReceiveIncomingCacheFileIsNotMoved`：使用隔离 `defaults`，在 `URL.cachesDirectory` 建临时文件调用 `receiveIncomingFile`，断言原件仍在且按独立外部文件登记，并在 `addTeardownBlock` 清理临时文件）。
- **代码块尾部伸长刷新旧末行底圆角**：`Packages/MarkdownCore/Sources/MarkdownCore/CodeBlockMap.swift:400-416`。补齐 `newEnd > oldEnd` 方向（可与缩短方向合并为 `let boundary = min(oldEnd, newEnd)`，当 `boundary <= edit.range.location && boundary > mapped[head].location` 时回退 1 码元重绘旧末行，去掉残留的下圆角），并补单测。
- **切文稿首帧预览行号与外部改名**：`App/Sources/UI/DocumentTabView.swift:103`、`178-208`、`299` 与 **`App/Sources/Preview/PreviewWebView.swift:880`、`1029-1039`、`1160-1166`**。消除 `previewInitialLine` 仅在 `.onChange(of: path)` 更新导致 `updateUIView` 首帧拿到「新 `path` + 上一篇行号」的问题（按 `session` 与 `model.windowID` 直接派生，避免调用带副作用的 `editorController` 计算属性），同时修复 `.edit -> .preview` 切换时同帧 `makeUIView` 早于 `.onChange(of: display)` 的滞后；在 `GFMPreviewWebView.Coordinator` 中改按 `ObjectIdentifier(session)`（而非 `documentPath` 字符串）判断文稿切换，避免外部改名同一会话时误清 `lastSyncedLine`、强制重载或误重置 `previewCrashed`（跨目录改名时仍须保持 `updateBaseIfNeeded()` 与回调 `registeredPath` 更新）。
- **`FormatBarModule.teardown()` 与 `FindModule.teardown()` 补发收起状态**：`App/Sources/Editor/Modules/FormatBarModule.swift:126-133` 与 **`App/Sources/Editor/Modules/FindModule.swift:25-29`**。`FormatBarModule.teardown()` 在置空 `accessoryBar` 前清空 `accessoryBar?.onWindowChange = nil` 并补发 `onScreen = false`；`FindModule.teardown()` 因在 `dismissFindNavigator()` 后立刻将 `textView.findModule = nil` 会吞掉异步 `findInteraction(_:didEnd:)`，同样需补发 `sessionChanged(active: false)`（防止 `WorkspaceShell.findingEditor` 永久卡死导致窄屏底部常驻面板不回归）。
- **`resolveConflict(using:)` 写块复核**：`App/Sources/Model/DocumentSession.swift:904-974`。在 `NSFileCoordinator` 写块内直接**比对磁盘正本原始字节**（`Data`，避免粗粒度时间戳精度丢失漏检），同时处理「此前不存在、现在出现」与读盘失败分支（中止覆盖并提示重试）；并补齐 `savingTask == nil`、`!isClosed`、`!wasDeletedRemotely`、`closingTask == nil` 守卫。顺带核查并注明 `resolveConflictByKeepingLocal`（`L864-900`）与 `resolveConflictByReloadingDisk`（`L830-860`，`revert` 后勿用旧 `decoded` 覆盖）的同类窗口。
- **审计补充（2026-12-15，施工前先看）**：
  - （已核对）`resolveConflict(using:)` 里也是 `_ = await document.revert(toContentsOf:)` 之后紧接 `applyReloadedContents(chosenDecoded)`，和 `resolveConflictByReloadingDisk` 同一个写法。**不能简单删掉 revert 之后那一句**：这两处调用 revert 时 `hasExternalConflict` 还是真（要到 `refreshRemainingConflictStateAfterResolution()` 才清），而 `handleExternalReload` 入口有 `!hasExternalConflict` 守卫，revert 期间重读到的内容进不了编辑器，删掉以后编辑区不会更新。要显式处理 revert 期间读到的那一版：只在没有重新进入冲突、会话没关的前提下，应用最新读到的内容。
  - （已核对）`049a75c` 之后 `handleExternalReload` 另有 `!wasDeletedRemotely` 守卫，改这一块时一并考虑。
  - （未核对）`resolveConflictByReloadingDisk`、`resolveConflictByKeepingLocal` 同样缺 `!isClosed`、`!wasDeletedRemotely`、`closingTask == nil` 守卫；`resolveConflict(using:)` 的写块因「磁盘正本在备份之后又被改了」或读盘失败而中止时，提示不该复用「无法写入所选版本，请检查文件权限后重试」。
  - （未核对）切文稿与外部改名：`DocumentTabView` 的 `.onChange(of: path)` 里会把 `previewCrashed` 置回 `false`，改按会话判断后要一起调；同一会话跨目录移动时只调 `MDPreview.setBase(nextBase)` 不会让 WebKit 重新请求已经解析过的图片和视频，基地址真变了要保留行号重新渲染一次；`PreviewWebView` 截图、滚动闭包里 `coord.activeDocumentPath == registeredPath` 的守卫要跟着改名更新。
  - （未核对）外接键盘（Q1）：`FileTreeFileRow` 在 `List(selection:)` 里还包着一层 `Button`，拆出高亮路径后要确认点 `Button` 时高亮同步更新（打开图片、PDF 走 QuickLook 时 `currentDocument` 不变），并定下焦点离开边栏以后高亮回不回到当前文稿。
  - （未核对）横屏小胶囊：上面的几何数字审计复算无误，但「夹紧后向上伸出的 5pt」说得不准：夹紧到 `[5, 49]` 以后热区上沿在顶栏内 `y = 5`，相对 30pt 胶囊的顶边 `y = 15` 向上伸出的是 10pt。`.offset(y:)` 只加在透明热区那一层，不要挪整个 `ZStack`；收起进度在 0.5–1 之间的过渡帧也要算进去。`AddressBarView.swift` 里的注释已经是「30pt」，过期的只剩 `MDMdERegressionTests.swift` 里那句「约 28pt」。本小节引用的 `WorkspaceShell.swift:1261`、`WorkspaceStoreTests.swift:611-621`、`WorkspaceLogic.swift:954`、`DocumentSession.swift` 的各个区间都已后移，按名字找。
  - （未核对）`ExternalDocumentRules.isCopyInsideContainer` 如果移除，它专属的 `ExternalDocumentRulesTests` 用例要一起处理。

#### 2C. 脚手架脚本与测试有效性修复

- **结论（2026-12-16，已完成，`27dbb9d`）**：下面几项都做了，详见 `docs/decisions.md` ADR-009「2026-12-16 补」和 `docs/pitfalls.md`「预览与语言服务」。施工时定下、和下文写法不同或多出来的几处：
  - **Exhibit B 的模板**：不限「末尾」，一份文本里先去掉第一处「标题加那句话」，再出现一次就当声明（附在全文前面、后面都拦得下）。那句声明的词之间允许折行、缩进、弯引号、逗号写在引号里，以及源文件注释的前缀（`*`、`#`、`//`、`>`、`;`）。`MPL-2.0-no-copyleft-exception` 原先就因不在白名单里被拦，现在报错写明是带 Exhibit B。`APPROVED_MPL_NO_EXHIBIT_B` 目前是空的（没有选用 MPL-2.0 的包）。审计补充第 3 条说的 `readEmbedded` 也加了同样的检查。
  - **`--check`**：Markdown 不按字段抽查，而是整份拆开、再按生成规则排一遍，要和文件一字不差（审计补充第 1 条：排版抽成 `renderMarkdown`、`renderJson`，生成和校验共用）；JSON 要和按 Markdown 排出来的单行 JSON 一字不差，对不上时报第一个不一样的组件和字段。另外查排序和重复。字体项按 `FONTS` 的名称认出来再核对许可证。可以指定文件（`--check 声明.md [声明.json] …`，JSON 跟在对应的 Markdown 后面）；有问题退出码 1，用法不对 2。入口守卫比的是真实路径（`fs.realpathSync`），不是下文写的 `path.resolve`：macOS 的 `/tmp` 是链接，按 `path.resolve` 比时入口悄悄不执行（`docs/pitfalls.md`）。
  - **排序**（审计补充第 2 条）：固定用 `Intl.Collator('en')`，没有改成按码位比，已提交的两份声明不用动。
  - **OFL-1.1**（审计补充第 3 条，核对属实）：从通用白名单挪到只对字体放行的那一组，`LegalNoticesTests` 同改。
  - **测试**：`scripts/third-party-notices.test.mjs` 9 条，标准 MPL-2.0 全文的样本放在 `scripts/fixtures/MPL-2.0.txt`（原样取自 dompurify@3.5.1 的 `LICENSE-MPL`），不读 `node_modules`。
  - **`isSafeHref`**：用例直接调用，另外过一遍整套渲染。`[文字](地址)` 里带 C0 控制符的，`InlineParser` 不当链接；DEL 和 GFM 自动链接里夹着的控制符（`https://example.com/\u{08}`）会走到 `isSafeHref`。只靠协议白名单也能拦下的 `java\tscript:` 测不出那道检查，用例里另放了协议合法、只多一个控制符的地址。
  - **粘贴门控**：两种都做了：抽出纯 `[UTType]` 判定 `ClipboardModule.pasteTypes(of:)`，再用假的 `UITextPasteItem` 走一遍真实的粘贴代理（纯文字当场交给系统；「文件」里拷来的 `.json` 走附件那条路，这篇不让加附件时弹提示、不插内容）。
  - **cla 测试、bootstrap**：照写。`AGENTS.md` 的常用命令加上了脚本测试和 `--check`。
- **`scripts/third-party-notices.mjs:170-173`（Q2 / Q8 已定）**：标准 MPL-2.0 正文本身就包含 Exhibit B 模板章节，当前正则 `/exhibit\s+b|incompatible\s+with\s+secondary\s+licenses/i` 会误杀所有附带标准 MPL-2.0 全文的包。修正为拦截真正宣告 Exhibit B 生效的标识/文本：
  - 拦截 SPDX `MPL-2.0-no-copyleft-exception` 与非模板的 `"This Source Code Form is \"Incompatible With Secondary Licenses\""` 声明（注意 MPL-2.0 正文使用**直引号 `"`** 而非弯引号，并兼容折行；扫描完整 MPL-2.0 全文时剥除末尾 `Exhibit B - "Incompatible With Secondary Licenses" Notice` 附录模板）；因仅扫 `LICENSE` 无法证明单个源码文件头不含 Exhibit B，配套增加 `APPROVED_MPL_NO_EXHIBIT_B` 人工确认白名单表。
  - **按 Q2 / Q8 补充轻量离线 `--check` 命令行入口**：不依赖 `node_modules` 与 `esbuild`，无参运行 `node scripts/third-party-notices.mjs --check` 时默认校验仓库中已提交的两份声明产物（`spikes/02-preview-web/dist/THIRD-PARTY-NOTICES.md` + `third-party-notices.json`，以及 `spikes/03-language-service/dist/THIRD-PARTY-NOTICES.md`；阶段 4 迁移后同步更新预览路径）的格式、许可证白名单、无空全文及 MD/JSON 一致性；漏依赖与产物漂移校验交给阶段 4 的 `node build.mjs --check`。**CLI 入口必须用 `process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)` 守卫**，防止阶段 4 执行 `node build.mjs --check` 时一 `import` 就误触发。
  - 新增 `scripts/third-party-notices.test.mjs`，覆盖标准 MPL-2.0 不误杀、真正 Exhibit B / `MPL-2.0-no-copyleft-exception` 被拦截、以及 `--check` 入口行为。
- **`scripts/cla.test.mjs:253-258`**：移除第 12 个测试 mock 中的 `&& optional`（改为对 `git/ref/heads/cla-signatures` 恒在 `optional` 为真时返回 `null`、为假时抛 404 错误），验证它确实能拦住旧版 `f22f4d6:scripts/cla.mjs` 漏传 `optional` 的 bug。
- **`scripts/bootstrap.sh:17-21`**：将 `cmake` 拆为 `optional` 提示（仅实验 04 需要），不再置位 `MISSING=1` 阻断常规检查。
- **补强两处单测覆盖缺口**：
  - `RichTextHTMLRenderer.isSafeHref`（`RichTextHTMLRenderer.swift:392` 当前为 `private static func`，须改为 `internal static func` 供 `@testable import MarkdownCore` 直接调用）测试含 Tab / C0 / DEL 控制字符的输入（不先被 `InlineParser` 拦掉）。
  - `ClipboardModule`（`App/Sources/Editor/Modules/ClipboardModule.swift:93-101`）抽取纯 `[UTType]` 判定辅助或在 `App/Tests/EditorInteractionTests.swift` 中通过 `UITextPasteItem` 桩对象补测 `hasTextType` / `public.file-url` 门控路径。
- **审计补充（2026-12-15）**：
  - （已核对）`third-party-notices.json` 顶层只有 `generator` 和 `components`，没有 MD 里的 `what` / `whatEn` 表头。离线比对 MD 与 JSON 要按组件段比，或者把渲染组件的那部分逻辑单独抽出来。
  - （已核对）`third-party-notices.mjs` 汇总组件时用不带语言环境参数的 `localeCompare` 排序，不同 `LC_ALL` 下顺序可能不一样，`--check` 会误报漂移：排序固定语言环境，或者改按码位比。
  - （未核对）离线白名单要放行字体项的 `LPPL-1.3c`（已提交的 `New Computer Modern`）；`OFL-1.1` 现在放在通用的 `ALLOWED_LICENSES` 里，没有限定只用于字体，和 `AGENTS.md` 第 5 条有出入（`LegalNoticesTests` 同此）；`readEmbedded` 没做 MPL Exhibit B 检查。

---

### 阶段 3：状态层结构重构（先契约、后拆分，不改外部行为）

> **前置条件**：阶段 1 与阶段 2 全部通过；本阶段原则上不引入功能变更。
> **可见性与封装提醒**：Swift 的 `private` / `fileprivate` 不跨文件，按 `extension` 拆分会把部分内部字段与辅助类型（如 `SendableBox`、`EditorPreferencesCodable`、`InFlightDownload`、`ScanSnapshot`、`WindowCallbacks`）放宽为 `internal`；阶段 3 的物理拆分仅作为阶段 1 收口显式状态机后的可读性整理，施工时避免把无关内部可变状态暴露给调用层。

#### 3A. 拆分 `App/Sources/Model/DocumentSession.swift`（1,831 行）

- **结论（2026-12-16，已完成，`33a81c1`，补修 `63164ad`，各窗口状态 `717116f`）**：按下面的切法拆成三个文件，外部行为没改。施工时定下、和下文写法不同或多出来的几处：
  - **状态留在核心文件里。** `DocumentSession+Conflict.swift` 是一个 `extension`，放三个冲突处理入口、冲突副本的读写和清理冲突版本。它不直接改会话的存储属性（唯一的例外是本来就可写的 `hasExternalConflict`：「保留我的版本」先放开写盘，存不进去再锁回去），改状态都调 `DocumentSession.swift`「冲突处理用到的会话状态」一节的方法：`beginConflictResolution()` / `endConflictResolution()` 替掉直接写 `isResolvingConflict`，`noteKnownDiskModificationDate(_:)` 替掉直接写 `knownDiskModificationDate`，`finishConflictResolutionAdoptingDisk(fallback:modDate:)` 是「重新载入磁盘版本」「选用某个冲突版本」原来各写一遍的收尾（revert、编辑器换成重读到的那一版、记修改时间、看剩下的冲突版本、通知文件列表），`unsavedLocalDataForBackup` 是这两处原来各写一遍的「本机没保存的改动编成数据」。所以 `isResolvingConflict`、`knownDiskModificationDate`、`conflictVersions` 的写入、revert 截读用的 `isCapturingRevertRead` 和 `revertReadContents`、`savingTask`、`closingTask` 都还是 `private`，这些状态怎么变在一个文件里能看全。
  - **`refreshConflictState()` 没有搬**（下文写的是搬进冲突文件）：它和 `refreshRemainingConflictStateAfterResolution()` 都要写 `conflictVersions`，搬过去就得把这个属性的写入放开给整个模块；调它的六处也有五处在核心文件里。
  - **放宽成 `internal` 的**：`matchesFile(at:)`、`latestTextSnapshot()`、`notifyShowToast(_:preferredWindowID:)`、`onFilesChanged`（不可变的闭包）、`canStartConflictResolution`、`isStillResolvable`、`refreshConflictState()`、`refreshRemainingConflictStateAfterResolution()`、`coordinatedReadDataWithModDate(at:)`、`coordinatedReadData(at:)`，以及文件末尾的 `SendableBox`（3B、3D 要用可以直接用，不用再各写一份）。审计补充里说要放宽的 `ISO8601DateFormatter.compactTimestamp` 没有放宽，搬进包里了。
  - **有意没放宽的三个**（`33a81c1` 里放宽过，补修时收回）：`hasPendingChanges` 不看会话载入完没有，1B 特意只给模块一个带「已载入」判断的 `hasUnsavedChanges`，会话池改问后者（原来写的就是 `isLoaded && hasPendingChanges`，同一个式子）；`applyReloadedContents(_:)` 会拿磁盘内容盖掉编辑器里没保存的输入（1A 丢稿的那条路径），`revertCapturingContents()` 是它的前一步，两个都只经 `finishConflictResolutionAdoptingDisk` 用。3B、3D 拆的时候照这个做法：别的文件要用到会改状态的私有成员，先在原文件里包成一个说得清用途的方法，不直接放开。
  - **下沉到 `MarkdownCore`**：`BackupFileName` 管冲突副本和「未保存的更改」副本的整个名字（清理设备名、按字节截原名、拼后缀），原来是 `DocumentSession` 上的 `sanitizedBackupComponent`、`boundedBackupBaseName`、`truncatedUTF8` 加两处就地拼的后缀；`FileNameTimestamp.compact` 是原来的 `ISO8601DateFormatter.compactTimestamp`，附件命名也用它，多了一个可选的时区参数给单元测试用，App 里不传，和原来一样。新加 16 条单元测试（`BackupFileNameTests`）；App 侧原来测设备名清理的那一条（`testConflictBackupLabelKeepsZeroWidthJoinerAndDropsControlCharacters`）跟着搬进包里，所以 `MDMdEModelTests` 少一条。
  - **没做的**：`DocumentSaveCoordinator.swift`（下文写的是可选）没有拆。保存串行化和磁盘比对、关闭共用 `savingTask`、`diskCheckTask`、`knownDiskModificationDate`，拆出去要么把这些状态放开，要么重新设计，不是只搬代码。`DocumentSession.swift` 还有 1,376 行，剩下成块的是各窗口的编辑器与滚动同步（约 350 行）和附件落盘（约 150 行），这次没碰。附件落盘这次仍没碰。
  - 核心文件加了分节标记（`// MARK:`），`currentDiskModificationDate()` 从文件末尾挪到「比对磁盘上的版本」一节，其余代码没有挪动顺序。
  - **各窗口的状态收成一个结构体（`717116f`，作者 2026-12-16 定做；这一条是改设计，不是搬代码）**：原来每个窗口的状态散在十个按 `windowID` 索引的集合里（`editorControllers`、`loadedControllerIDs`、`controllerAccessOrder`、`windowCallbacks`、`previewScrollHandlers`、`previewSnapshotProviders`、`scrollSyncByWindow`、`liveTopLineByWindow`、`previewScrolledLineByWindow`、`pendingJumpLineByWindow`），两个释放函数各自手工清十个，`releaseEditorControllers(notIn:)` 只从其中四个里找过期的窗口。现在是一张表 `windows: [UUID: WindowState]`，窗口关了或不再开着就整份丢掉；「最近用过的窗口」从数组改成每个窗口身上的序号；三个通知函数里选窗口的那一段并成 `callbacks(preferring:)`。**唯一改了的行为**：只留下过滚动位置的窗口关掉以后，修剪时一样清掉（原来不清；现有调用点没看到真的漏清）。这部分原来没有测试，先补了 `DocumentSessionWindowTests` 11 条。细节和改这张表时的规矩见 `docs/decisions.md` ADR-007「2026-12-16 补：同一篇文稿在各个窗口里的状态收成一个结构体」。

- `DocumentSession.swift`：核心状态、生命周期、读写与 `DiskReloadResult`、单步保存协调（或把串行保存队列独立为 `DocumentSaveCoordinator.swift`），以及 `applyExternalBatchReplacement`（`L999-1019`，不属于冲突逻辑）。
- `DocumentSessionPool.swift`：从 `L1440` 迁出 `DocumentSessionPool`（连同 `FileOperationBlocked` `L1419-1436`；会话池、多窗口引用计数、空闲修剪、并发全量落盘）。
- `DocumentSession+Conflict.swift`（或 `DocumentConflictResolver.swift`）：三个冲突解决入口、`refreshConflictState` 与全版本备份逻辑（实际区间为 `L829-997` + `L1088-1093` + `L1124-1191`；共享备份命名辅助 `L1213-1254` 同时供 `saveCopyOfCurrentText` `L1194-1211` 复用）。
- 尽量将不依赖 `UIKit` 的纯判定逻辑（如 `DiskReloadResult` 判别、冲突备份文件名截断）下沉至 `Packages/MarkdownCore` 并配单元测试。
- **审计补充（2026-12-15）**：`DiskReloadResult` 已在 1A 放进 `Packages/MarkdownCore`（已核对），这一条只剩冲突备份名截断待下沉。拆成多个文件时还要放宽为 `internal` 的符号（未核对）：`ISO8601DateFormatter.compactTimestamp`（`saveConflictBackups`、`saveCopyOfCurrentText`、`saveAttachment` 三处共用）、`DocumentSession.matchesFile`、`DocumentSession.hasPendingChanges`。本小节的行号区间都是基线上的，`ff78a0d` 时文件是 1,952 行（`AppModel.swift` 4,328 行、`CloudPreferencesSync.swift` 611 行），按 `// MARK:` 和符号名重新量。

#### 3B. 拆分 `App/Sources/Model/AppModel.swift`（4,126 行）

- **结论（2026-12-16，已完成，`d467a11`）**：`AppModel.swift`（拆之前 4,339 行）拆成下面八个文件，这个文件名不再有。外部行为没改。施工时定下、和下文写法不同或多出来的几处：
  - **八个文件**：`AppModelTypes.swift`（378 行，值类型）、`SharedAppStore.swift`（1,041 行）、`WindowModel.swift`（711 行：存储属性、生命周期、当前标签页的派生属性、弹窗互斥、共享与导出）、`WindowModel+Tabs.swift`（290 行：选中、新建、复制、重排、重新打开标签页，总览用的截图，预览与查找，标签页的标题）、`WindowModel+Navigation.swift`（662 行：后退前进、打开文稿和链接，离开文稿和关标签页的事务）、`WindowModel+Search.swift`（330 行）、`WindowModel+FileOperations.swift`（720 行）、`WindowModel+Persistence.swift`（371 行：路径变了以后改本窗口里的引用，存取上次的标签页）。核心文件和文件操作比 400–700 行的目标略多。
  - **带不变量的状态留在核心文件里，仍然私有**（照 3A 的做法）。扩展文件要改它们，调 `WindowModel.swift`「给扩展文件用的窗口状态」一节的方法：
    - 哪些标签页正在存盘、等着关掉或换页（`pendingTabClosures`），和钉住常驻文件面板用的 `isSavingBeforeClose`。后者永远等于「前者不空」，原来在离开、关闭两处事务里各手工维护一遍，现在是 `isSettlingTabs(_:)`、`beginSettlingTabs(_:)`、`endSettlingTabs(_:)`。
    - 文件列表里拷贝、剪切的项目（`fileClipboard`）：`setFileClipboard(_:path:)`、`clearFileClipboard()`。
    - 共享表单是否在显示（`isPresentingShareSheet`）：`shareFileTreeItem` 没有搬去文件操作，留在核心文件的「共享与导出」一节，和弹窗互斥的几个判断在一个文件里，所以它和 `hasOtherModalPresented`、`hasSheetPinnedModal` 都还是私有的。
    - 这个窗口是不是负责存标签页的主窗口（`persistsPrimaryTabs`）：`saveTabs()` 改问已有的只读属性 `isPrimaryTabPersistence`。
  - **恢复上次的标签页改成先读出结果、再套到窗口上**（这一处是改写法，不是原样搬）：原来的 `restoreTabs()` 一边读存下来的记录一边改窗口，它由 `init` 调用，搬去别的文件就得放开成谁都能调，而第二个窗口调它会把自己的标签页换成主窗口的。现在读取和清理在 `WindowModel.savedTabs(in:store:)`（持久化文件；只读偏好和工作区，返回 `SavedTabs`），核心文件里私有的 `restoreTabs()` 按原来的顺序把结果赋给 `tabs`、`selectedID`、`recentlyClosed` 并弹提示。读取那一段的语句没有动，只把三处赋值换成了局部变量和返回值。
  - **放宽成 `internal` 的**：四个后台任务的句柄 `textSearchTask`、`globalReplaceTask`、`pendingQuickLookTask`、`pendingCopy`（只能取消或换成新任务，没有要守的不变量，包一层方法也只是原样转手；声明处写了归哪个文件用）；只读的查询 `tab(showingDocument:)`。除此以外没有放开的。存标签页用的 `tabsKey`、`SavedTabsPayload` 跟着搬进持久化文件，`EditorPreferencesCodable` 跟着搬进 `SharedAppStore.swift`，都还是私有的。
  - **关标签页放在导航文件里**（下文没有写放哪）：`closeTab`、`closeOtherTabs`、`closeAllTabs` 和离开文稿的事务在一个文件里，`leaveDocument`、`closeAfterSavingStandaloneTabs`、`closeTabs`、`TabCloseOutcome`、不存盘直接关的 `finishClosingTab`、`recordClosed` 就都还是私有的。标签页文件里是不用先存盘的那些操作。
  - **没做的**：`SharedAppStore.swift` 没有再拆（下文写的是可按需）。1,041 行里 iCloud 云盘和偏好同步的桥接约 480 行，这两块共用十个私有状态：`isApplyingCloudChange`、`isInitialized`、还没落到本机磁盘的云端收藏和它们首次收到的时间、`preferencesSyncPrompt`、`isConfirmingPreferencesSync`、`isDisablingICloudDrive`、`iCloudStateTask`、补建「斟酌笔记」用的两个标记。拆出去要么把它们全放开，要么先把状态收拢、重新设计，不是只搬代码；要做的话是一次单独的改动，先补用例（记在 3E-1）。**2026-12-16 补**：3E-1 把其中五个收拢了，文件仍然不拆（作者定，理由见 3E-1 小节）。
  - 原文件开头的总说明分到了 `SharedAppStore.swift` 和 `WindowModel.swift` 的开头，后者列了各扩展文件放什么。各文件里的代码除上面列的改动外和拆之前逐字相同，标签页文件和导航文件里几段的先后顺序重排过。
  - 先补了 8 条用例（`App/Tests/WindowModelTests.swift`）：恢复标签页 4 条、文件列表的拷贝剪切粘贴 3 条、快速查看 1 条。这几处原来没有直接的测试；8 条在拆之前的实现上全部通过，拆完也全部通过。存盘期间关标签页、换页的那一套原来就有用例（`DocumentSessionTests`）。

- `AppModelTypes.swift`：纯值类型与请求模型（`DocDisplay`、`NavButtonBehavior`、`FileTreeOpenBehavior`、`QuickOpenMode`、`BrowserTab`、`Pending*`、`ActiveSheet`、`AppVersion` 等，`L19-379`）。
- `SharedAppStore.swift`：跨窗口共享状态（`L380-1297`，连同 `L3968-3995` 的 `EditorPreferencesCodable`），可按需将 iCloud / 偏好同步桥接拆为独立协调方法或文件。
- `WindowModel.swift`：单窗口核心状态与标签页列表（注意除下方 4 个扩展外，剩余区段 `L1301-1771`、`L2330-2459`、`L2555-2620`、`L2737-2862`、`L3604-3641`、`L3997-4126` 合计约 970 行；若需严格控制在 400–700 行，可额外拆出 `WindowModel+Tabs.swift` 与 `WindowModel+Commands.swift`）。
- 按高内聚职责抽离（每块尽量控制在 ~400–700 行，避免再出现 4,000 行大文件）：
  - `WindowModel+Navigation.swift`（或独立 `TabNavigationCoordinator`）：统一承载带 `(sourceTabID, expectedDocument)` 事务绑定的 `leaveCurrentDocumentIfNeeded`、`closeAfterSavingStandaloneTabs`、前进/后退/历史跳转与 `openFile`。
  - `WindowModel+Search.swift`：路径直达、异步防抖全文搜索与全局替换。
  - `WindowModel+FileOperations.swift`：协调文件操作与多窗口广播（`L2863-3603`，约 740 行）。
  - `WindowModel+Persistence.swift`：跨窗口引用更新与持久化（`L3642-3966`）。

#### 3C. 查清各弹窗记的路径，跟着路径改标签页的循环收成 `BrowserTab` 上的方法（原 3D-1）

> 2026-12-16，3B 施工时通读 `AppModel.swift` 记下的，原是候选的 3D-1；作者同日定提到拆 `WorkspaceStore` 之前做。
> 提前的理由：这一项和后面的 3D、3E 里，只有它可能查出用户看得见的问题，而且在 1B 管的离开保护旁边；拆 `WorkspaceStore` 只是为了好读，晚做没有代价。两者改的文件不重合（这里是 `WindowModel+Persistence.swift`、`AppModelTypes.swift`，3D 只改 `WorkspaceStore.swift`），先做哪个都不妨碍另一个。实际还改了 `WindowModel+Navigation.swift`（`resolveUnsavedClose`）和 `MarkdownCore`，`WorkspaceStore.swift` 没有碰。
> 先查清、后收方法。查出真问题要改行为的，先写用例复现再修，和收方法分开提交；收方法是改写法，不是搬代码，先补用例、在旧实现上跑通再改。下面的函数名、行数以 `c34e5dd` 为准。

- **结论（2026-12-16，已完成，修 `faaab84`，收方法 `18556df`）**：先查清，查出来三处会做错对象或让人误会，先写用例复现再修；然后把循环收成 `BrowserTab` 上的三个方法，类型连同方法下沉到 `MarkdownCore`。施工时定下、和下文写法不同或多出来的几处：
  - **下面那个「可能出问题的例子」查清了，结果和推的不一样。** 补救框开着时文稿在另一个窗口里被删，会话不是被 `pruneAllUnusedSessions()` 修剪掉的：删除、替换、移除外部文件夹、关 iCloud 云盘都先经 `withClosedDocuments` 把会话存好关掉，存不进就挡住这次操作。所以走到 `broadcastDeletedPrefix` 时改动已经存进原件（原件随后进了「最近删除」），没有丢。留下的问题是补救框不收：再点「存一份到斟酌里」什么都不做也不提示。换 Apple 账号是例外，旧账号的会话存不进就直接放弃（`forceCloseOrDiscard`，原来就这样定的）。
  - **用例另外复现了两处会做错对象的**：删除确认框开着，另一个窗口把同名文稿移进来替换掉它问的那一篇，再点「删除」删掉的是刚移进来的那一篇；两个同名的外部文件夹，「移除」确认框开着，另一个窗口先移除了它，剩下的顶了它的名字，再点「移除」移掉的是另一个文件夹。两处的共同点是旧路径马上被另一个项目占了。
  - **每个字段怎么定的**（下文的清单漏了 `pendingRemoveWorkspace`、`pendingDeleteAppFolder`、`fileImporterRequest`、`quickLookURL`、`searchHits`，一并定了）：

    | 字段 | 改名、移动 | 删除、被替换、关 iCloud | 理由 |
    | --- | --- | --- | --- |
    | `pendingUnsavedClose` | 收起（原有） | **收起（新）** | 重试按旧路径核对；删除前会话已经存好关掉，补救框没有对象了 |
    | `renameRequest`、`pendingDeleteRequest`、`pendingDeleteAppFolder`、`pendingRemoveWorkspace` | **收起（新）** | **收起（新）** | 问的是一个现有的项目，标题或说明里写着名字；项目变了这次提问作废，不让它落到占了旧路径的别的项目上 |
    | `pendingMoveConflict` | **收起（新）** | **收起（新）** | 只看要移的项目和要移进去的文件夹；目标里那个同名的没了不收，回答时移动会按当时的情况重新判断 |
    | `pendingConflictReloadPath`、`pendingUTF8ConvertPath`、`activeSheet`、`pendingActiveSheet`、`fileClipboard`、`lastOpenedFolder` | 跟着改（原有） | 收起或清掉（原有） | 标题里不带名字，换个路径照样成立 |
    | `createItemRequest`、`fileImporterRequest` | 不管 | 不管 | 回答时按当时的文件列表找目标文件夹，没了就报「新建文稿失败」「导入失败」，不会把删掉的文件夹建回来；系统的文件选择器也不由我们从底下收走 |
    | `pendingMissingLocalLink`、`pendingGlobalReplace` | 不管 | 不管 | 链接：打开前核对文件还在，新建按完整路径建（本来就会补建中间的文件夹）。替换：确认时逐篇重新找、重新数，找不到的跳过 |
    | `revealTarget`、`pendingFindPath`、`quickLookURL`、`searchHits`、`fileTreeHighlight` | 不管 | 不管 | 前两个只留一小会儿，用的时候核对过；快速查看拿的是文件地址，交给系统；搜索结果和高亮打开前核对文件还在 |

    「收起」的实现是 `WindowModel+Persistence.swift` 的 `dismissRequests(about:)`，改名、删除、关 iCloud 三处广播进来时各调一次。规则也记在 `docs/decisions.md` ADR-007「2026-12-16 补：等用户回答的请求里记的路径」。
  - **`resolveUnsavedClose` 选了另存却取不到会话时报「无法另存」并停下**，不再悄悄接着关标签页。按上表正常走不到这里，是堵口子。
  - **收成三个方法**（`MarkdownCore/BrowserTab.swift`）：`rewriteDocumentPaths(_:)` 按映射改前进后退记录和「前进」栈里的路径；`replaceDocumentsWithStartPage(where:)` 把记录里符合条件的文稿换成起始页，返回有没有换掉的；`removeDocuments(where:)` 是前者再加上从「前进」栈里去掉。下文说的八处「换成起始页」和四处「改路径」都改成调它们；`pruneStaleICloudTabs` 对记录和「前进」栈用的条件不一样，`savedTabs(in:store:)` 不清「前进」栈，这两处用 `replaceDocumentsWithStartPage`。本窗口标签页的循环（顺带作废旧截图）和「最近关闭」的清理在 `WindowModel+Persistence.swift` 里各收成一个私有函数。这个文件从 401 行减到 317 行。
  - **类型下沉了**：`DocDisplay`、`TabPage`、`TabHistoryEntry`、`BrowserTab` 从 `AppModelTypes.swift` 搬到 `Packages/MarkdownCore/Sources/MarkdownCore/BrowserTab.swift`，除了加 `public` 和下面两点，逐字照搬。存进偏好的格式没变，App 侧有用例钉着（`testSavedTabFormatStaysReadable`：现在的格式、更早只存页面的格式、读不出来的记录）。
    - `historyEntries`、`historyIndex` 改成只读（`public private(set)`）：「至少有一页、位置在范围里」原来只靠初始化器保证，外面可以直接赋值；循环收走以后外面不用再赋值了。
    - `savedTabs(in:store:)` 里「记录为空就补一个起始页」「把位置夹回范围」两句删了：解码出来的标签页都经过初始化器，这两句走不到。
    - 多了一个常量 `TabHistoryEntry.startPage`（起始页、显示方式是编辑），顶替原来各处重复写的那一句。
  - **看到但没有改的**（读代码推出来的，**未验证**）：iCloud 在 App 运行中变成不可用时，`pruneStaleICloudTabs` 把索引里已经没有的云端文稿换成起始页，换之前不看会话有没有没保存的改动，换完以后这个会话没有标签页指着；这时开着的补救框不收，留着还能另存。真机上这种时候系统会不会直接结束 App 没有查过。要不要处理由作者定。**作者 2026-12-16 晚定改，见 3E-6 第 1 件；已改（`3262bb9`）。****2026-12-16 补**：当天上午派了一个会话在 iPad Pro 上查，给八个文件加了临时诊断日志（`DiagLog`）、写了一个按脚本驱动真机的界面用例，装了诊断包；测试运行器要在 iPad 上输密码才能开启 UI 自动化，卡在这一步，实验一次也没有跑成，被作者中断，**仍然未验证**。诊断改动没有提交，3D 做完以后清掉了。再查的话，先在 iPad 上手动放行 UI 自动化，或者改成人按步骤操作、只取日志。
  - **用例**：修之前 7 条（`WindowPendingRequestTests`，旧实现上 6 条失败，「不管」的那一条通过）；收方法之前 7 条（`WindowModelTests`「跟着路径改标签页」一节：改名、删除、关 iCloud、状态落定后清理、冷启动清洗、恢复时换旧路径、存取格式，在收之前的实现上全部通过，收完也全部通过），包里 9 条（`BrowserTabTests`）。下文问的「关 iCloud、状态落定后清理对标签页和『最近关闭』的效果有没有用例」：原来没有，这次补了。

- **先查清：各个等用户回答的请求里记的路径，改名和删除管的不是同一批**（现状已核对，是不是问题未核对）。
  - 改名（`rewriteWindowReferences`）管：标签页与「最近关闭」的记录和前进栈、`lastOpenedFolder`、`pendingUnsavedClose`（收起）、`pendingConflictReloadPath`、`pendingUTF8ConvertPath`、`fileClipboard`、`activeSheet`、`pendingActiveSheet`。
  - 删除（`cleanupWindowDeletedPrefix`）和关 iCloud（`cleanupICloudContainerPaths`）管的是同一批，但少一个 `pendingUnsavedClose`：补救框绑着的文稿被删以后，它不会被收起。
  - 三个函数都不管：`renameRequest`、`pendingDeleteRequest`、`pendingMoveConflict`、`createItemRequest`、`pendingMissingLocalLink`、`pendingGlobalReplace`、`revealTarget`、`pendingFindPath`（`fileTreeHighlight` 由 `FileTreePanel` 跟着当前文稿走）。
  - **一个可能出问题的例子**（未核对：2026-12-16 读代码推出来的，没有写用例复现）：补救框开着的时候文稿被删，`cleanupWindowDeletedPrefix` 不收起 `pendingUnsavedClose`，只把标签页里的这篇换成起始页；`SharedAppStore.broadcastDeletedPrefix` 接着调 `pruneAllUnusedSessions()`，这时已经没有标签页指着这篇，它的会话可能被关掉。用户再点「存一份到斟酌里」，`resolveUnsavedClose`（`WindowModel+Navigation.swift`）里 `sessions.existingSession(for:)` 取不到会话，`if keepCopy, let session` 不成立，既不另存也不提示，直接 `retry()`，用户会以为存下了。
  - 没有试过这些弹窗开着的时候，另一个窗口或另一台设备把它指的文稿改名、移走、删掉会怎样：可能只是接下来的操作报错，也可能有该跟着改、该收起的。施工时给每个字段定「跟着改 / 收起 / 不用管」并写明理由；发现真有问题的，先写用例复现再改。
- **再收方法：跟着路径改标签页的循环收成 `BrowserTab` 上的方法**（改动小）。位置：`WindowModel+Persistence.swift`。
  - **现状（已核对）**：「把前进后退记录里符合条件的文稿换成起始页，再清前进栈」写了八处：`cleanupWindowDeletedPrefix`、`cleanupICloudContainerPaths`、`scrubPersistedICloudTabs` 各对标签页和「最近关闭」写一遍，`pruneStaleICloudTabs` 一处，`savedTabs(in:store:)` 一处（条件不同，还要迁旧版路径、记下找不到的名字）。「把路径前缀换成新的」在 `rewriteWindowReferences` 里对标签页和「最近关闭」各写一遍，「迁旧版路径」在 `savedTabs(in:store:)` 里也是各一遍。
  - **做法**：收成 `BrowserTab` 上的两三个方法（把符合条件的文稿换成起始页、按映射改路径），配单元测试，上面这些地方改成调用。`BrowserTab` 现在在 App 里（`AppModelTypes.swift`），依赖包里的 `TabHistory`；这几个方法不碰界面，能不能连类型一起下沉到 `MarkdownCore`，施工时看。
  - **现有的用例**：直接走到这些函数的只有 `WindowModelTests`（3B 补的恢复标签页 4 条、`testRenameAndDeleteUpdateTabsAndClipboard`）和 `ICloudSyncTests.testColdStartIdentityChangeScrubsPersistedICloudTabsBeforeWindowMounts`。关 iCloud、状态落定后清理（`cleanupICloudContainerPaths`、`pruneStaleICloudTabs`）对标签页和「最近关闭」的效果有没有用例，未核对。

#### 3D. 拆分 `App/Sources/Model/WorkspaceStore.swift`（3,657 行，原 3C；Q3 已定立即拆，作者 2026-12-16 改到 3C 之后）

- **结论（2026-12-16，已完成，`386c5a4`）**：`WorkspaceStore.swift`（拆之前 3,659 行）拆成九个文件，外部行为没改。下面的切法写在 3A 之前，「施工前核对」里提的三件事都定了。施工时定下、和下文写法不同或多出来的几处：
  - **九个文件**：`WorkspaceStoreTypes.swift`（190 行：分区、工作区记录、文件操作的结果和报给用户的错误）、`WorkspaceStore.swift`（1,264 行：存储属性、生命周期和所有会改状态的操作）、`WorkspaceStore+Queries.swift`（213 行：按逻辑路径的只读查询，展示用的路径和名字）、`WorkspaceStore+ExternalFiles.swift`（242 行：系统交来的单个文稿）、`WorkspaceStore+ICloud.swift`（271 行：容器的地址判断和首次初始化，同步状态的查询，批量下载）、`WorkspaceStore+Scanning.swift`（269 行：算快照的纯函数）、`WorkspaceStore+FileOperations.swift`（382 行：新建、重新命名、删除）、`WorkspaceStore+MoveCopy.swift`（606 行：导入、移动、拷贝、同名替换）、`WorkspaceStore+Coordinator.swift`（419 行：地址与目录的比较，`NSFileCoordinator` 封装，起不重名的名字）。下文写的是六个：值类型和查询辅助各单独成了一个文件，文件操作按下文的备选一分为二。
  - **会改状态的函数都留在核心文件里，所以核心文件有 1,264 行，是下文估的两倍。** 存储属性的写入一律私有（`private` 或 `private(set)`），扩展文件只能读；每组状态怎么变，在核心文件对应的一节里能看全。「施工前核对」里列的各组：
    - **扫描结果**：照建议做。调度（`rescanAllWorkspacesAsync`、`refreshFileIndex`、`scanTask`、`needsScan`）和 `applyScanSnapshot` 留在核心文件，算快照的三个静态函数和 `ScanSnapshot` 搬进 `+Scanning`。
    - **iCloud 下载状态**：整组留在核心文件「iCloud 容器状态与按需下载」一节（236 行）：`updateICloudState`、`applyMetadataAvailability`、`rebuildFolderDownloadSummary`、`ensureDownloaded`、`cancelDownloadWaiter`、`markDownloadSucceeded`、`markDownloadFailed`，和它们都要用的只读查询 `fileAvailability`。别的只读查询、首次初始化和批量下载搬进 `+ICloud`。没有收成子对象。（2026-12-16 补：3E-3 收了，这一节现在 81 行，见 3E 小节。）
    - **外部文件夹（书签、挂载、卸载）**：「这组怎么收要单独想」的结论是这次不收，整组留在核心文件「外部文件夹的挂载表」一节（339 行）：`loadSavedBookmarks`、`persistBookmarks`、`reloadWorkspaceList`、`mountExternalFolder`、`unmountExternalWorkspace`、`consumeShiftedWorkspaceNames`、`recordShiftedExternalWorkspaceNames` 和三个只有它们用的小辅助。`mountExternalFolder` 175 行里对 `savedBookmarks`、`externalWorkspaces`、`scopedURLs` 的改动散在七个分支里，搬出去要么包一串原样转手的方法，要么把函数从中间切开，都是改写法；而安全作用域这一段现有的用例兜不住：测试里挂的是 App 自己临时目录下的文件夹，按文档 `startAccessingSecurityScopedResource()` 对这种地址返回 false，`scopedURLs` 里的配对走不到（这一点是按文档推的，**没有实测**）。所以 `+ExternalFiles` 里只有独立外部单文件的接入。（2026-12-16 补：3E-4 收了，见 3E 小节。那里在 iOS 27.3 模拟器上实测，这种地址开始访问返回 true，配对的代码原来就走得到，只是开始、结束的次数从外面数不出来；上面按文档推的不对。）
    - **独立外部单文件**：登记表（`standaloneBookmarks`、`standaloneFileURLs`、`unavailableStandaloneFiles`）和它的读取、保存留在核心文件，三份记录放开成只读。改它的地方收成两个方法：`registerStandaloneFile(at:url:lastKnownPath:bookmarkData:replacing:)`（登记或更新一条；`replacing` 是原件在外面被移走以后旧的那一条，同一步里取下）和原有的 `removeStandaloneSingleFile(at:)`。接文稿的流程（`receiveIncomingFile`、`registerExternalSingleFile`、`migrateStandaloneExternalMove` 等）搬进 `+ExternalFiles`，改成调这两个方法。
    - **根文件夹的 ID 和附件设置**：照建议包成 `managedRootFolderDidRename(_:from:to:)`、`managedRootFolderWasDeleted(_:folderName:)`，`rename`、`trashOrDelete` 改成调它们；设置键的拼法收到 `assetSettingsKey(origin:folderName:id:)` 一处（`rootLooseAssetFolderSetting` 里查旧版「斟酌（根目录）」的那一个键没动）。
    - **`workspaces`**：`syncAppDocumentsAndCombineWorkspaces` 原样留在核心文件，没有拆成两步。
  - **改了写法的只有两处**（登记表、根文件夹的身份），先补了 7 条用例（`App/Tests/WorkspaceStoreStateTests.swift`）：根文件夹改名以后 ID 和设置跟着走（本地、iCloud 各一个同名的，互不影响）、改成「斟酌笔记」以后设置跟到内置工作区上、删掉以后再建同名的是新的（没删成时设置还在）；原地打开的文稿登记一次、重复登记、同名的另一篇、原件没了又回来、在外面被改名和换文件夹、移除引用不动原件。每种情形都另建一个存储对象读回来，当作下次启动。7 条在拆之前的实现上全部通过，拆完也全部通过。「施工前核对」问的现有用例覆盖到哪几组：碰到这两组的只有改名跟着走的两处（`testCaseOnlyRenameAndCaseInsensitiveCreateCollision`、`testICloudContainerFlattensTopLevelFoldersAndDeduplicatesWithLocalNames`）和登记后读回来的一处（`testCloseSavesStandaloneDocumentAndRestoresBookmark`）；其余几组没有改写法，没有逐条核对。
    - `migrateStandaloneExternalMove` 原来先取下旧的一条、再起新名字；现在先起名字、最后一步里新旧一起换。起名字时本来就把旧名字排除在外，结果一样，存进偏好的也还是一次。
  - **放宽成 `internal` 的**（不可变的、只读的，或者不碰状态的）：
    - 存储属性：`defaults`（`let`；各个键仍然私有，iCloud「建过默认文件夹」标记的键跟着用它的代码去了 `+ICloud`）、注入的三个磁盘操作 `trashItem`、`downloadUbiquitousItem`、`evictICloudDirectory`（`let`），登记表的三份记录（只读）和记录的类型 `SavedStandaloneFile`。
    - 只读的：`builtInRootURL`、`iCloudBuiltInRootURL`、`fileAvailability(for:)`、`creationFolderURL(_:)`、`reservedRootFolderNames`、`ScanSnapshot`。
    - 不碰状态的函数：`canonicalURL`、`listTopLevelItems`、`buildSnapshot`、`moveToTrash`，和 `+Coordinator` 里八个协调读写的封装（`coordinatedCreateFile`、`coordinatedRenameItem`、`coordinatedMoveItem`、`coordinatedMoveItemSync`、`copySavedItem`、`coordinatedCopyItem`、`coordinatedCopyItemSync`、`deletePermanently`）。
    - 由 `init` 调用的 `adoptLeftoverInboxCopies()`：它只把 `Documents/Inbox` 里剩下的拷贝挪进「外部文稿」，不改存储的状态，再调一次也只是把新落进去的拷贝挪走，所以直接放开了，没有照施工提示拆成两步。
    - 会改状态、给扩展文件调的只有四个起了名字的方法：`registerStandaloneFile`、`removeStandaloneSingleFile`、`managedRootFolderDidRename`、`managedRootFolderWasDeleted`。
  - **仍然私有的**：所有存储属性的写入；`scopedURLs`、`externalWorkspaces`、`savedBookmarks`、`lastShiftedWorkspaceNames`、`appDocumentsIDByName`、`iCloudDocumentsIDByName`、`assetFolderSettings`、`normalizedKeyByLogicalPath`、`inFlightDownloads`、`scanTask`、`needsScan` 连读也没有放开。由 `init` 或扫描调用、会改状态的 `ensureDefaultWorkspaceSeeded`、`loadSavedBookmarks`、`loadStandaloneBookmarks`、`loadAssetFolderSettings`、`reloadWorkspaceList`、`applyScanSnapshot`、`syncAppDocumentsAndCombineWorkspaces` 留在核心文件里没动。
  - **没做的**（记进 3E-2 到 3E-4）：外部文件夹的挂载表、iCloud 下载状态没有收成子对象；`syncAppDocumentsAndCombineWorkspaces` 没有拆成「算出列表」和「套上」。这三处都是改设计或改写法，不是搬代码。
  - **怎么核对的**：用脚本按行号区间把原文切到九个文件，脚本核对过 3,659 行每一行都有去处、只搬一次，每个区间两头都以空行分界；然后才改可见性和那两处写法。按行比对，原文 3,659 行里 3,578 行逐字留在新文件里，其余 81 行是：放宽可见性的声明、两处改写换掉的语句、四个旧的分节标记。各节的先后重排过（比如挂载、卸载从 iCloud 那一节末尾挪到了挂载表一节），函数体除上面列的以外没有动。
  - **看到、随后改了的（`edbc654`，作者定改）**：`ICloudSyncTests.testPendingICloudLoadPreservesSavedFavoritesUntilContainerResolves` 只等到容器不再是「加载中」就断言文件已经在索引里，而 `updateICloudState` 是先改状态、再等扫描套上，中间有一小段对不上；`testAutoDetectICloudDriveAutoEnablesOnlyWhenNonEmptyAndRespectsExplicitDisable`（2B 记过偶发失败）是同一种写法。两条都改成等要查的文件进了索引再断言，只改测试。3D 验证时见到的那次失败是工作区里的临时诊断日志改了时序带出来的，干净的树上旧写法连跑 15 次没有复现，详见第三节总览表 3D 一行。App 里用到同一个等待（`waitForICloudStateResolution`）的两处随后调的 `registerExternalSingleFile`、`receiveIncomingFile` 自己会重新扫描，不受这一小段影响（读代码确认的）。

按其现有 `// MARK:` 边界拆分（有一段不能照原样切，几组状态也要先定去向，见下面「施工前核对」）：

- **施工提示（3B 做完后补，2026-12-16）**：照 3A、3B 的做法。先把原文件按行号区间切到新文件（切之前核对每一行都搬到、只搬一次），再改可见性；带不变量的私有状态留在核心文件里，扩展文件经核心文件里起了名字的方法改，只放开不可变的、只读的和后台任务的句柄。由 `init` 调用、又会改状态的私有方法（3B 里的 `restoreTabs()`）不要直接放开，拆成「读出结果」和「套到对象上」两步。静态存储属性可以写在扩展里，跟着用它的代码走。改了写法的地方先补用例，在旧实现上跑通再拆。
- **施工前核对（2026-12-16 补，以 `ecbac8f` 为准，逐个函数查过）**：下面的切法写在 3A 之前，照原样切会碰到三件事，先定好、写进本小节再动手。
  - **行号后移了 2 行。** `bf22e71`（2B）在第 460–500 行之间多了 2 行，下面各段从「独立外部单文件」起都比写的行号大 2（比如「iCloud 容器状态…」这一节现在从第 1308 行开始）。按 `// MARK:` 和函数名找。
  - **「iCloud 容器状态…」这一节的末尾不是 iCloud。** 从 `mountExternalFolder`（现第 1787 行）到这一节结束，是 `mountExternalFolder`、`unmountExternalWorkspace`、`consumeShiftedWorkspaceNames`、`recordShiftedExternalWorkspaceNames`、`removeStandaloneSingleFile`，管外部文件夹的挂载、卸载和独立外部单文件，应该放进 `+ExternalFiles`，不放 `+ICloud`。挪过去以后 `+ICloud` 约 480 行，`+ExternalFiles` 约 1,010 行，超出 400–700 行的目标，可以再分成「独立外部单文件」（约 290 行）和「外部文件夹：书签、挂载、卸载」（约 730 行）两个文件。
  - **几乎每组状态都只在核心文件以外的某一节里改。** 按上面的施工提示，存储属性留在核心文件里、仍然私有（`private` 或 `private(set)`），扩展文件要改就经核心文件里起了名字的方法。哪个函数改哪个存储属性（「改」指赋值和增删）：
    - **扫描结果**：`folders`、`files`、`childPaths`、`rootLooseFilesBySection`、`urlByLogicalPath`、`normalizedKeyByLogicalPath` 只在 `applyScanSnapshot` 里整份套上。扫描已经是「后台算出 `ScanSnapshot`、再套到对象上」的写法，建议调度（`rescanAllWorkspacesAsync`、`refreshFileIndex`，和它们手工保持一致的 `scanTask`、`needsScan`）与 `applyScanSnapshot` 留在核心文件，只把算快照的 `nonisolated static` 函数搬进 `+Scanning`；`ScanSnapshot` 要从文件私有放宽。`applyScanSnapshot` 末尾调 iCloud 那一节私有的 `rebuildFolderDownloadSummary()`。
    - **iCloud 下载状态**：`metadataAvailabilityByPath`、`activeDownloadPaths`、`folderSyncStatusByPath`、`foldersWithDownloadableItems`、`inFlightDownloads` 只在 iCloud 那一节改（`updateICloudState`、`applyMetadataAvailability`、`ensureDownloaded`、`markDownloadSucceeded`、`markDownloadFailed`、`rebuildFolderDownloadSummary`）；`placeholderURLByLogicalPath`、`diskAvailabilityByLogicalPath` 由 `applyScanSnapshot` 整份套上，下载成功、失败和收到元数据时再逐条改；`iCloudState` 由 `init` 和 `updateICloudState` 改。这一节里大半是只读的查询（`availability(for:)`、`displayPath(of:)`、`diskName(for:)` 等），可以直接搬；改状态的那几个函数要么留在核心文件，要么把这组状态收成一个子对象再搬，不要直接放开 setter。
    - **外部文件**：`scopedURLs`、`externalWorkspaces`、`savedBookmarks` 由书签那一节（`loadSavedBookmarks`、`reloadWorkspaceList`）和挂载、卸载改；`standaloneFileURLs`、`standaloneBookmarks`、`unavailableStandaloneFiles` 由独立外部单文件那一节和 `removeStandaloneSingleFile` 改，后者由文件操作那一节的 `trashOrDelete` 调；`lastShiftedWorkspaceNames` 只在挂载那一段里改。`scopedURLs` 里每放进一项都配着一次 `startAccessingSecurityScopedResource()`，移出时调 `stopAccessingSecurityScopedResource()`，在 `reloadWorkspaceList`、`mountExternalFolder`、`unmountExternalWorkspace` 里各自手工配对，这组怎么收要单独想。
    - **根文件夹的 ID 和附件设置**：`appDocumentsIDByName`、`iCloudDocumentsIDByName` 由 `syncAppDocumentsAndCombineWorkspaces` 建，文件操作那一节的 `rename`、`trashOrDelete` 跟着根文件夹改名、删除去改；`assetFolderSettings` 除附件位置那一节外，也由这两个函数和 `unmountExternalWorkspace` 改。`rename`、`trashOrDelete` 里设置键的前缀（`folder:`、`icloud-folder:`、`id:`）是就地拼的，和附件位置那一节的 `assetSettingsKey(for:)` 各写一份。建议包成两个起了名字的方法（「根文件夹改名了」「根文件夹没了」），键的拼法只留在 `assetSettingsKey` 一处。
    - **`workspaces`** 只在 `syncAppDocumentsAndCombineWorkspaces`（书签那一节）里改，扫描、挂载和 `reloadWorkspaceList` 都调它。书签那一节搬走的话，这个函数留在核心文件，或者拆成「算出列表」和「套上」两步。
  - 现有的 `App/Tests/WorkspaceStoreTests.swift` 覆盖到上面哪几组，未核对；改了写法的组先补用例。

- `WorkspaceStore.swift`：核心存储字段、默认工作区初始化（`L1-457`）、附件位置设置（`L737-800`）与查询辅助（`L2318-2436`），合计约 640 行。
- `WorkspaceStore+ExternalFiles.swift`：独立外部单文件接入（`L458-736`）与安全书签加载/挂载外部文件夹（`L801-1305`），合计约 784 行（**排除 `L737-800` 附件位置**）；另要加上 iCloud 那一节末尾挂载、卸载的那一段，见「施工前核对」。
- `WorkspaceStore+ICloud.swift`：iCloud 容器状态、首次初始化、回收与实时同步状态（`L1306-2015`，约 710 行；末尾挂载、卸载那一段挪去 `+ExternalFiles`，挪完约 480 行）。
- `WorkspaceStore+Scanning.swift`：目录树扫描与索引构建（`L2016-2317`，约 302 行）。
- `WorkspaceStore+FileOperations.swift`：协调写盘与文件操作（`L2437-3420`，约 984 行；若需进一步控制单文件体量，可再按「新建/改名/删除」与「导入/移动/拷贝」一分为二）。
- `WorkspaceStore+Coordinator.swift`：`NSFileCoordinator` 底层后台封装（`L3421-3657`，约 237 行）。

#### 3E. 拆完以后的结构收尾（作者 2026-12-16 定做）

> 3B、3D 施工时通读 `AppModel.swift`、`WorkspaceStore.swift` 记下的，都是结构上的，读代码时没有发现已经出错的地方。
> **编号就是做的顺序：一项一个会话，做完一项再开下一项，不并行。** 一个子阶段差不多就用满一个会话的上下文（3A–3D 每个会话峰值 33–52 万 token），几项放进一个会话会中途压缩，前一项的细节只剩摘要。3E-2 到 3E-4 都改 `WorkspaceStore.swift` 的核心文件，只能排队；3E-1 改的文件和它们不重合，也不和它们同时做：两边都要在同一台模拟器上跑 `MDMdEModelTests`，同一个检出里的两个会话还会互相带进没提交的改动（3D 验证时那次测试失败就是这样来的）。
> 每一项都是改写法或改设计，不是搬代码：先补用例、在旧实现上跑通，再改，各做一个独立提交。不改外部行为，非改不可的先停下来问作者。
> **3E-6 例外**：它是 2026-12-16 和作者把各阶段记下的「看到但没有改的」「待作者确认」统一过一遍以后定做的行为修正，改的就是外部行为，放在 3E 最后做，写法见 3E-6。
> 函数名、行数：3E-1、3E-5 以 `c34e5dd` 为准，3E-2 到 3E-4 以 `386c5a4` 为准，3E-6 以 `1b454b6` 为准（第 6 件以 `62b5f85` 为准）。

- **3E-1：`SharedAppStore` 里 iCloud 云盘和偏好同步共用的状态收拢**（价值最大，改动也最大；改设计）。位置：`SharedAppStore.swift`，这两块约 480 行，共用十个私有状态（清单见 3B 小节开头「没做的」）。只改这个文件、`MarkdownCore` 和测试。
  - **结论（2026-12-16，已完成，`04f3350`）**：下面「能先收的」三样都收了，外部行为没改，`SharedAppStore.swift` 从 1,041 行到 1,036 行。十个私有状态里动了五个，另外五个（`isInitialized`、`preferencesSyncPrompt`、`isConfirmingPreferencesSync`、`isDisablingICloudDrive`、`iCloudStateTask`）没动。（3E-6 第 4、5 件会把下面收出来的 `UnresolvedRemoteFavorites`、`ICloudSeedSchedule` 连同用例删掉；第 4 件已删 `UnresolvedRemoteFavorites`，`0b4ee7a`；第 5 件已删 `ICloudSeedSchedule`，`5e3d3a3`。）施工时定下、和下文写法不同或多出来的几处：
    - **还没落到本机磁盘的云端收藏**：`unresolvedRemoteICloudFavorites`、`unresolvedRemoteFirstSeen` 收成 `MarkdownCore.UnresolvedRemoteFavorites`。四处成对的清空改成 `removeAll()`，`mergeRemoteICloudFavorites` 里十来行改成一句 `update(with:finishedInitialGather:now:)`，外面只读 `preserved`。宽限期的算法是逐句照搬的：过了宽限期的那一条时间还记着（不重新计时），初扫完成之前就收到的从收到那一刻算。
    - **`isApplyingCloudChange`**：改名 `isPushingToCloudSuppressed`，只由 `withoutPushingToCloud(_:)` 置位、复位，四处改成调它。改名是因为四处里有两处不是在套用云端的改动，而是只清本机的列表、不让清过的列表推上去。出作用域时恢复成进来之前的值，原来是直接置假；四处之间现在没有嵌套（逐处读过），两种写法结果一样。
    - **补建「斟酌笔记」的两个标记没有并成一个枚举**，收成 `MarkdownCore.ICloudSeedSchedule`（两个字段、四个方法，方法交出「现在就做的那一次补建」）。并不成的原因：两个标记可以同时成立。等初扫完成的时候再调一次 `enableICloudDrive()`，等着的那一次不变，新的请求留给下一次容器接好；并成「没有请求 / 等容器接好 / 等初扫完成」三态就得给这种情形另定行为。界面上走不到（等初扫时开关是开着的，只能去关），代码里走得到，所以照原样留成两个字段。
    - **先补的用例**：App 侧 9 条（`App/Tests/SharedAppStoreCloudStateTests.swift`），在收之前的实现上全部通过，收完也全部通过。未落盘的收藏 2 条（晚到的首次同步通知重新比对时算在本机这边、关同步时清掉）；不往云端推 3 条（文件落盘后并进来、容器接好后清失效的收藏、冷启动换账号清本机的云端收藏；关 iCloud 云盘那一处原来就有，`testICloudAutoSeedDisableEvictAndDefaultCreateLocation`）；补建 4 条（自动接上的容器不替用户建、用户打开开关的请求只管一次、容器当时接不上时请求留着、正在关闭时拨开关不留下请求）。包里 18 条（`ICloudSyncStateTests.swift`：宽限期 9 条、补建时机 9 条）。上文「能先收的」里说没找到直接测宽限期的用例：确实没有，App 侧也测不了，见下一条。
    - **App 侧测不到的两条路**：宽限期要「初扫已完成」，等初扫完成再补建要「开着元数据查询」，测试里的 `ICloudSyncService` 都不启动元数据查询（模拟器没登录 Apple 账号），这两条路走不到；让它走得到要改 `ICloudSyncService`，不在这一项的范围里。所以这两段逻辑下沉以后只有包里的单元测试，App 里接上的那几句是读代码核对的。换账号、关 iCloud 云盘时清掉未落盘收藏的效果也只体现在重新计时上，同样只有单元测试（`removeAll()` 之后重新计时）。
    - **反向核对**：在收完的实现上逐处改坏八处，各跑一遍 App 侧的 9 条，看是不是对应的那一条报错：关同步时不清未落盘的收藏、做本机快照时不带上它们、三处「不往云端推」各去掉一处（并进云端收藏、清失效的收藏、清本机的云端收藏）、补建的请求不用掉、容器不可用时把请求丢掉、正在关闭时照样接受打开开关。八处都是对应的那一条报错，「容器不可用时把请求丢掉」另外多带出一条（「请求只管一次」那条里，拨开关以后也要先经过一次「连接中」）。每次改坏跑完就恢复，恢复以后的文件和提交的一样。
    - **看到但没有改的**（读代码推出来的，**未验证**）：
      - 用户打开开关的请求在容器接好的那一刻并进「等初扫完成再做的那一次」。这之后、初扫完成之前容器又离开了可用（重新连接、换账号），那一次作废，「没有就补建」也跟着没了：容器再接好时只按平时的规矩（从没建过、容器又是空的才建）。**作者 2026-12-16 定：不改。**理由：要在容器接好到初扫完成的几秒到几十秒里、同一个账号下容器被重新连接一次才会碰到，顺着 `ICloudSyncService` 找到的路只有两条（这段时间里去关 iCloud 云盘又被有冲突的文稿拦下；系统发了账号变化的通知而账号其实没变，系统会不会这样发没有验证）；碰到了只是少建一个文件夹，不丢数据、不会多出「斟酌笔记 2」，关掉开关再开一次就补上；改它是改行为，改的又是模拟器上走不到的那条路，而且请求只在内存里，打开开关后几秒内退出 App 一样会丢，只改这一处堵不全。真机上测补建时要是真出现「打开开关后没建斟酌笔记」，再回来改（容器离开可用时把请求放回去，换账号、关闭时才丢，约十行）。`ICloudSeedScheduleTests.testCancellingDropsTheDeferredRequestAndTheForceItCarried` 钉的是现在的行为。**同日补**：作者随后定把补建改成打开开关时问用户（3E-6 第 5 件），这一条随之不存在。
      - `preferencesSync.onAccountDidChange` 回调里清未落盘收藏的那一句是多余的：同步开着时紧接着进 `.disabled` 又清一遍，同步关着时本来就是空的。照原样留着。（3E-6 第 4 件删 `UnresolvedRemoteFavorites` 时这个回调没有用处了，一起删了。）
    - **拆不拆文件：不拆（作者 2026-12-16 定）。**照下文的几条看：
      - 收藏那一组现在是一个值类型加一个带作用域的方法，要跨文件用还得再包成一个由核心文件 `let` 持有的对象，这一步不难。
      - 卡在函数上。存储属性的 `didSet` 只能写在核心文件里：九个设置的 `didSet` 调 `pushPreferencesToCloudIfNeeded()`，`favorites` 的调 `pushICloudFavoritesToCloudIfReady()`，`syncsPreferencesWithICloud` 的直接改 `preferencesSyncPrompt`；`init` 调 `wireCloudServices()`，重扫调 `mergeRemoteICloudFavorites`，iCloud 云盘那块也调它和 `pushICloudFavoritesToCloudIfReady()`。两块搬去扩展文件，这些函数（两个推送、合并，接线或者它接上的八个回调处理函数）都得从 `private` 放开成 `internal`，而它们除了做本机快照的那一个都会改状态：谁都能调 `mergeRemoteICloudFavorites`、`handleICloudIdentityChange`，等于把状态从后门放开。3D 把会改状态的函数都留在核心文件里是同一个理由；照那个标准，这两块约 480 行里能搬的只有 `makeSyncedPreferencesPayload` 这样的只读函数，搬了也小不了多少。
      - 两块各自的状态：`preferencesSyncPrompt` 有十处写，分在六个函数里（一处在 `didSet` 里），走「核心文件里包方法」就是原样转手的 setter；`isDisablingICloudDrive`、`preferencesSyncPrompt`、`isConfirmingPreferencesSync` 是界面在观察的属性，走「收成一个类型」要改成转发子对象的属性。
      - 真要拆，得把两块各自做成一个对象（不是扩展），自己持有状态和私有函数，再反过来引用共享存储去改收藏、最近项目和展开状态。这是重新设计，而且把最要紧的「什么时候推」拆到三个互相引用的对象里，不比现在好读。文件现在 1,036 行，比没拆的 `WorkspaceStore.swift`（1,264 行）、`DocumentSession.swift`（1,397 行）小。
    - **验证**（iPhone 13 mini，iOS 27.3 模拟器）：`MarkdownCore` 286/286（新增 18 条）；`MDMdEModelTests` 167/167（新增 9 条），连跑 3 轮都是 167/167。界面回归用例两条通过（`testFilePanelContextShareAndPlusMenuCreatePrompt`、`testRenameRightAfterCreateKeepsLatestText`；跑它们是为了让正式的 iCloud 接线走一遍，模型测试里的同步服务都是注入的）。Debug（含 UI 测试目标）、Release 模拟器构建从头构建，零警告，Release 包抽查通过。没有界面改动；`verify.mjs`、语言服务的测试没有重跑（没改 `src/`），iPad 上没有跑。规则记在 `docs/decisions.md` ADR-007「2026-12-16 补：`SharedAppStore` 里管……的几个标记收拢」，真机项记进了第六节，未验证。
  - **为什么**：这就是第一节说的那种散落的标记位。它们管的是「什么时候可以把本机的收藏推上云端」，判断错了会把别的设备上的收藏清空。
  - **能先收的（现状已核对）**：
    - `unresolvedRemoteICloudFavorites` 和 `unresolvedRemoteFirstSeen`（还没落到本机磁盘的云端收藏，和它们首次收到的时间）：四处一起清（换号的回调、`handleICloudIdentityChange`、`clearLocalICloudContainerReferencesWithoutPushingFavorites`、同步关掉时），`mergeRemoteICloudFavorites` 里一起改。可以收成一个值类型；里面「初扫完成后再留 300 秒」的判断是纯逻辑，下沉到 `MarkdownCore` 配单元测试。按关键字在 `ICloudSyncTests` 里没有找到直接测这个宽限期的用例（没有逐条读）。
    - `isApplyingCloudChange`（套用云端来的改动时不反推回去）：四处置位，`applySyncedPreferences`、`mergeRemoteICloudFavorites` 用 `defer` 复位，`clearLocalICloudContainerReferencesWithoutPushingFavorites`、`pruneStalePathsAfterICloudResolution` 是手工置位再复位。可以收成一个带作用域的方法。
    - `shouldForceSeedICloudDefault` 和 `pendingICloudSeedAfterGather`（补建「斟酌笔记」用的两个标记）：看能不能并成一个状态。
  - **拆不拆文件**：收完以后照下面几条给出结论，报给作者确认；要拆就另开一个会话，照 3B、3D 的做法逐行核对。不为了拆文件扩大 3E-1 的范围。
    - **硬条件：拆出去不放开状态。** `private`、`private(set)` 不跨文件，存储属性只能写在核心文件里，搬到别的文件的代码要改状态只有三条路：放开成 `internal`（不行）；核心文件里给每种改法包一个起了名字的方法（一两个可以，多了就是一串原样转手的方法，3D 因此没收挂载表）；把这一块的状态收成一个类型，和这块代码放在同一个文件里，核心文件只用 `let` 持有它。
    - **两块共用的是收藏那一组**（现状已核对）：`isApplyingCloudChange` 两块都置位；还没落到本机磁盘的云端收藏两块都读写（iCloud 云盘那块换号、清引用时清空，偏好同步那块合并、做快照、阶段变化时读写）；`isInitialized` 两块都读，只在 `init` 里改，不算。只有一块用的：偏好同步的 `preferencesSyncPrompt`、`isConfirmingPreferencesSync`，iCloud 云盘的 `isDisablingICloudDrive`、`iCloudStateTask` 和两个补建标记。
    - **拆成 `SharedAppStore+ICloudDrive.swift`、`SharedAppStore+PreferencesSync.swift` 两个文件的条件**：收藏那组收成一个自己保证「一起清、一起改」的对象，两块只调它的方法；两块各自的状态也都能走第二或第三条路。有一个状态得放开写入，或者得包一串转手的方法，就不拆。两块一起搬进一个文件也要过同一关。
    - 不拆的代价小：这个文件 1,041 行，比留着没拆的 `WorkspaceStore.swift`（1,264 行）、`DocumentSession.swift`（1,397 行）还小。只收上面三样的话，两块各自的状态没动，搬出去估计要包七八个转手的方法，多半是不拆（2026-12-16 读代码估的，未核对）。
- **3E-2：`syncAppDocumentsAndCombineWorkspaces` 拆成「算出列表」和「套上」**（改写法，改动小）。它在 `refreshFileIndex` 里先改了 `workspaces`，后台算完快照才套上文件索引，中间有一小段两边对不上（1E 小节记过的中间态）。拆成两步以后工作区列表可以和快照一起套上。它还顺手给没见过的文件夹名分配 ID（`appDocumentsIDByName`、`iCloudDocumentsIDByName`），拆的时候这一步归哪边要定。
  - **结论（2026-12-16，已完成，`3c027d0`）**：分成了两步，重新扫描时工作区列表和文件索引一起换上。只改了 `WorkspaceStore.swift`（1,264 行到 1,284 行）、`WorkspaceStore+Scanning.swift` 和测试。
    - **两步**：`makeWorkspaceList(prefetchedICloudTopItems:)` 只算出现在该有的列表，不改 `workspaces`；函数体是原来的照搬，只把最后的赋值换成返回。`refreshFileIndex` 拿这份列表在后台扫出快照，`buildSnapshot` 把它按着扫的那份列表带在快照里（`ScanSnapshot.workspaces`），`applyScanSnapshot` 把列表和文件索引一起换上，所以两样不会拿错一份。中间又来了改动（`needsScan`）、这一轮作废时，列表跟着作废。`init` 里也是先合成、扫完一起套上。
    - **ID 的分配归「算出」这一步**（上文留着要定的）：没见过的文件夹名在 `makeWorkspaceList` 里就记进 `appDocumentsIDByName`、`iCloudDocumentsIDByName`，不等换上，所以它不是纯函数，这是唯一的副作用。理由：同一个文件夹不管算了几遍、最后换上的是哪一遍，ID 都是同一个；等换上才记的话，两遍都还没换上的合成（一轮扫描还在后台、挂载又合成了一遍）会给同一个文件夹两个 ID，换上时还得对账。算出来又作废的那一遍只是把 ID 先占着，没有人看得到。分配的时机和原来一样，`managedRootFolderDidRename`、`managedRootFolderWasDeleted` 不用动。
    - **挂载、卸载外部文件夹的先后没有动**：`mountExternalFolder`、`unmountExternalWorkspace` 改完挂载表以后调 `applyWorkspaceListThenRescan()`，列表马上换上、文件索引等随后的重新扫描，和原来一样。这是 `workspaces` 唯一一处不跟文件索引一起换的地方，中间那一小段两边仍然对不上（刚挂上的文件夹已经在列表里、索引里还没有，刚卸掉的反过来）。没有改成一起换：那是改这两个操作的行为，而且卸载时安全作用域在换列表之前就放掉了，一起换的话卸掉的文件夹会在列表里多留一个扫描的时间，点它只会报错；要改得先把「放掉作用域」挪到扫描之后，属于 3E-4。**作者 2026-12-16 定：只改挂载，放在 3E-4 里做；卸载不改**，见 3E-4 的补记。（同日补：3E-4 做了，`applyWorkspaceListThenRescan` 没有了，卸载里换列表的那一句写在 `unmountExternalWorkspace` 里。）
    - **顺带的两处写法**：`reloadWorkspaceList` 改名 `reloadExternalWorkspaces`，只重新解析书签（重建 `scopedURLs`、`externalWorkspaces`），不再顺手换列表。`mountExternalFolder` 里原来有两处合成（重新解析之后一处，重新授权补上地址或者拿不到书签的分支末尾又一处），并成收尾的一处；这几处之间没有让出主线程，界面看到的只有最后那一份，结果一样。
    - **先补的用例**（`App/Tests/WorkspaceListTests.swift`，4 条）：
      - 在改之前的实现上通过的三条：列表里有什么、按什么顺序（内置的「斟酌笔记」、文稿目录里的文件夹、iCloud 容器里的文件夹、挂载的外部文件夹、「外部文稿」；隐藏的文件夹、`Inbox`、指向文件夹的符号链接、散文件不算；同名的外部文件夹后一个带序号；下次启动合成出来的是同一份）；根文件夹的 ID 在重新扫描之间不变（运行中才出现的文件夹、几次扫描叠在一起也一样）；扫描进行中又来了改动（外面多出文件夹、挂载、卸载，各在先开始的那次扫描走到不同地方时插进来），最后套上的是新的那一份。
      - 在改之前的实现上不过的一条：像界面那样用 Observation 看着 `workspaces` 和 `folders`，哪个变了就在那段代码让出主线程以后核对「列表里的工作区和索引里的顶层文件夹是同一批」。十次改动（外面多出、少掉文件夹，App 里新建、改名、删除根文件夹，iCloud 里新建，第一篇原地打开的外部文稿登记、移除，iCloud 云盘不可用、又可用）：改之前十次都对不上，改完全部对上。挂载、卸载不在这一条里。
    - **读代码看到的**（**未验证**，都没有改）：
      - 原来还有一种中间态：根文件夹在磁盘上改好名、`managedRootFolderDidRename` 还没调的那一刻赶上一轮扫描，新名字会先带着一个新的 ID 出现在列表里，下一轮才换回原来的 ID。现在那一轮的列表作废，看不到了。没有写用例复现。
      - `SharedAppStore.handleICloudStateChange`、`rescanAndCheckExternalModifications` 先记下 `workspaces`、等扫描回来再比出新出现的工作区。别的操作带起的那轮扫描还没套上时，新工作区现在算在后来这一次头上；原来列表在扫描一开始就换了，后来的这一次看不到它是新的。两边做的都是展开分区，做两次结果一样。
      - `makeWorkspaceList` 仍然在主线程上读磁盘（文稿目录的顶层、各文件夹有没有 `.git`、「外部文稿」文件夹），和原来一样；iCloud 容器的顶层照旧在后台先列好。挪到后台要让 ID 的分配离开主线程，没有做。
    - **验证**（iOS 27.3 模拟器）：`MDMdEModelTests` 171/171（新增 4 条），连跑 3 轮（iPhone 13 mini）。界面回归用例：iPhone 13 mini 上 `testFilePanelContextShareAndPlusMenuCreatePrompt`、`testRenameRightAfterCreateKeepsLatestText` 各通过一次；iPad Pro 13 英寸（M5）上后一条 2 轮通过，删除步骤都执行了，没有新的 `MDMdE-*.ips`。iPhone 13 mini 上后一条另有两次每一步都报 `App animations complete notification not received`、各等满 60 秒（两次都从「新建文稿」的命名框里输完名字起，这时这次测试还没做过文件操作），手动停掉了：对 App 进程采样，主线程和别的线程都空闲、CPU 0%。把 `HEAD`（没改的实现）检出到临时目录对照：紧接着跑的那一次在启动 App 之前的第一步就等不到空闲，可能是上一次卡住留下的状态，不能算数；重启这台模拟器以后，没改的实现连跑 3 轮通过，改完的实现连跑 3 轮也通过（删除步骤都执行了）。是 1E 小节记过的同一个没查明的现象，没有迹象和这次改动有关；卡住的状态像是留在模拟器里的，重启模拟器以后没有再出现。Debug（含 UI 测试目标）、Release 模拟器构建从头构建，零警告，Release 包抽查通过。没有界面改动；`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`）。规则记在 `docs/decisions.md` ADR-007「2026-12-16 补：工作区列表先算出来，和文件索引一起套上」，真机项记进了第六节，未验证。
  - 排在 3E-3、3E-4 前面：挂载（`mountExternalFolder`）和 `reloadWorkspaceList` 都调这个函数，`applyScanSnapshot` 末尾接着 3E-3 的下载状态汇总。先分成两步，后两项就在新写法上改，不用回头再动。**做完以后的入口**：3E-3 接着改 `applyScanSnapshot`（末尾的 `rebuildFolderDownloadSummary()` 没动）；3E-4 接着改 `reloadExternalWorkspaces`（原 `reloadWorkspaceList`）和 `applyWorkspaceListThenRescan`。
- **3E-3：`WorkspaceStore` 里 iCloud 下载状态收成一个子对象**（改设计）。位置：`WorkspaceStore.swift`「iCloud 容器状态与按需下载」一节，236 行。
  - **结论（2026-12-16，已完成，`45cedff`）**：收成了两个类型，`WorkspaceStore` 只持有它们，外部行为没改。`WorkspaceStore.swift` 从 1,284 行到 1,117 行，「iCloud 容器状态与按需下载」一节从 236 行到 81 行。
    - **同步状态表**：`MarkdownCore.ICloudItemStatusTable`（值类型，227 行）。原来的七个存储属性收在里面：`placeholderURLByLogicalPath`、`diskAvailabilityByLogicalPath`、`metadataAvailabilityByPath`、`normalizedKeyByLogicalPath`、`activeDownloadPaths`、`folderSyncStatusByPath`、`foldersWithDownloadableItems`。只经七个方法改，每个方法改完都在同一步里重算文件夹的汇总：`replaceScanResults`、`replaceMetadata`、`removeAllMetadata`、`downloadDidStart`、`downloadDidSucceed`、`downloadDidFail`、`downloadDidEnd`。原来的 `applyMetadataAvailability`、`fileAvailability`、`rebuildFolderDownloadSummary`、`markDownloadSucceeded`、`markDownloadFailed` 的函数体搬进了这些方法，判断条件逐句照搬。下文「现状」说的「下载成功、失败还要回头改扫描结果里的两张表」：这两张表现在归状态表，`applyScanSnapshot` 每次把扫到的整份交给它（末尾的 `rebuildFolderDownloadSummary()` 换成了 `iCloudItems.replaceScanResults(…)`），成功、失败时由它自己逐条改。
    - **并发下载的去重**：`InFlightDownloads`（`App/Sources/Model/InFlightDownloads.swift`，一个类，145 行），照下文的建议单独拆出来，不知道文件索引和同步状态。`join` 搭上正在进行的那一次，搭不上时 `start` 另开；等待的人各自在 `Download.wait()` 里等，一个不剩才取消底层的任务。原来写在 `ensureDownloaded` 里的下载结束那一段（「这一次还算不算数」判断了三遍）在它里面，判断的先后没有变。
    - **通知是四个，不是下文说的两个**：`Observer` 有 `succeeded`、`rescan`、`failed`、`ended`。「成功」「失败」之外多出来的两个：`ended` 是这个路径从表里撤下（状态表要在这时才把它移出「正在下载」）；`rescan` 是成功以后、撤下以前，等待的人里有人要求了重新扫描。原来成功以后是「改表 → 等扫描 → 撤下」三步，扫描期间它仍然算在下载中，还可能被新的一次顶掉；并成两个通知就得改这个先后，所以照原样分开。先后固定：`succeeded`（接着 `rescan`）或 `failed`，然后 `ended`，最后等待的人才拿到结果；被顶掉的那一次不报。
    - **`WorkspaceStore` 里留下的**：`iCloudState`（没动）、`private(set) var iCloudItems`、`private let inFlightDownloads`，和四个函数：`updateICloudState`、`applyMetadataAvailability`、`ensureDownloaded`（搭不上的时候先看用不用下，要下就 `start`，把四个通知接到状态表和重新扫描上）、私有的 `downloadDidFail`（判断是不是取消，给状态表一个现查磁盘的闭包）。`fileAvailability(for:)` 只读，挪到了 `WorkspaceStore+ICloud.swift`。
    - **存储属性的写入仍然私有**：状态表是值类型，修改方法要经 `iCloudItems` 的写入口，写入口是 `private(set)`，扩展文件和界面读得到、改不了；去重表是 `private let`，核心文件以外看不到。没有为了拆而放开的。
    - **状态表为什么是值类型、放进包里**：它是几张表和合并的规则，没有任务，也不读磁盘（下载失败时要现查的磁盘状态由调用方用闭包给）。App 侧的用例只造得出「占位文件」和「出错」两种磁盘状态，本机有旧的一份、上传中、有冲突这几种要真的 iCloud 文件才有，模拟器的临时目录里没有；下沉以后每一种都有单元测试。
    - **现有用例覆盖到哪些**（上文留着要核对的）：`ICloudSyncTests` 里碰到这组状态的有四条。`testICloudPlaceholderScanningCollisionAndDeduplication`（占位文件扫出来是未下载，真文件到位以后占位的记录取下）、`testFailedICloudDownloadCanRetryIsNotCachedAndAutoRecovers`（下载超时以后是出错、文件和文件夹都可以重试，重试成功回到已是最新）、`testSharedInFlightDownloadDeduplicatesAndCancellationPreservesOtherWaiter`（两个人共用一次下载，取消一个不碍另一个；开始下载以后盖过元数据里旧的出错）、`testFolderSummaryBadgesRecursiveDownloadAndDatalessMetadata`（文件夹汇总、批量下载、元数据报下载中和出错）。没有覆盖到的：等待的人全部取消、取消以后还没停下来时又来一次、等最新版不搭普通的下载、`rescanOnComplete` 两种取值、本机有旧的一份时下载失败和取消、元数据报「已是最新」清掉旧的出错记录、下载完成不等元数据刷新、容器不可用时清元数据。
    - **先补的用例**：App 侧 9 条（`App/Tests/ICloudDownloadStateTests.swift`），补的就是上一条列的没覆盖到的几样，每条在各个停下来的时刻另外核对「每个文件夹的徽标都等于它下面所有文件的状态合起来」。在改之前的实现上 9 条全部通过（另连跑 10 轮，90/90），改完也全部通过。包里 13 条（`ICloudItemStatusTableTests.swift`），其中一条用固定种子的随机数把七种修改方法乱序调 3,000 步（包括没开始就报成功这类乱序的调用），每一步都核对汇总。去重表自己的约定 7 条（`App/Tests/InFlightDownloadsTests.swift`：通知的先后、被顶掉的不报、扫描期间被顶掉不报撤下、取消）。测试里控制底层下载的闸门是两个测试文件共用的（`App/Tests/DownloadGate.swift`）。
    - **反向核对**：在收完的实现上逐处改坏，看是不是有用例报错，每次跑完就恢复（恢复以后的文件和提交的逐字节一样）。状态表里 19 处（七个修改方法里六个各去掉重算汇总，「成功」那一个没有试：那时文件还算在下载中，重算出来的值一样；成功时不取下占位的记录或磁盘那边的旧状态或不改元数据、把上传中也当成已是最新、取消记成出错、取消以后本机有旧的一份不让再下、有占位记录时也去查磁盘、元数据报已是最新时不清旧记录、缺内容的记录也清、正在下载的不压过别的、正在下载的也算可下载、汇总把不在索引里的文件算上、汇总不看元数据标出来的文件），每处都有单元测试报错。App 一侧 15 处：`WorkspaceStore` 里 7 处（开始下载不记进状态表，成功、失败、撤下、重新扫描四个通知各不处理，容器不可用时不清元数据，取消当成出错），去重表里 8 处（被顶掉的下载也报成功、也报失败、也撤下，已经取消的还能搭，要等最新版的也搭普通的下载，后来的人要求的重新扫描不算数，一个人取消就取消底层的下载，先交结果再撤下）。14 处有用例报错；没有报错的是最后一处「先交结果再撤下」：这两步在同一段同步代码里，等待的人要等这一段跑完才轮得到，对调以后没有差别，不算漏测。
    - **和原来不一样的地方**（界面上的表现没有变；细节在 `docs/decisions.md` 同名的补记里）：
      - `@Observable` 按属性记依赖，原来六个被观察的属性各记各的，现在是 `iCloudItems` 一个。多出来的重新求值只有一种：文件树里不在 iCloud 上的文件行，原来不跟着实时元数据变，现在元数据每报一次也重新求值（iCloud 文件行和所有文件夹行原来就会）。只有屏幕上的行受影响；**没有量过**，记进了第六节。
      - 容器不可用、清元数据的那一步，文件夹的汇总跟着重算，原来要等随后的重新扫描（那次扫描回来以后 iCloud 的文件夹整个从列表里拿掉）。下载成功、失败的那一步也多算一遍汇总，值和原来一样。
      - `WorkspaceStore` 已经释放的时候，取消了的等待者原来要等底层下载结束才返回，现在马上返回。App 里走不到。
    - **读代码看到的**（**未验证**，都没有改）：
      - 预览里另有一份并发下载的去重：`PreviewWebView.swift` 的 `PreviewCloudDownloadCoordinator`（一个 actor，按规范化的磁盘路径记，超时 25 秒），给预览页里的云端图片和音视频用，直接调 `ICloudSyncService.ensureDownloaded`。它的下载不经 `WorkspaceStore.ensureDownloaded`，状态表不知道，文件面板里的徽标要等系统的元数据报上来才变成下载中。两份没有并：隔离方式不一样（那边在主线程以外被 `WKURLSchemeHandler` 调），超时也不一样，并起来是改预览的行为。
      - `DocumentSession` 打开没有接到 `WorkspaceStore` 的文稿时（`downloadCloudFile` 为 nil）也直接调 `ICloudSyncService.ensureDownloaded`，同样不进状态表；正式的 App 里文稿会话都由 `DocumentSessionPool` 建、接了 `WorkspaceStore`，走不走得到这一支没有核对。
      - `ScanSnapshot.normalizedKeyByLogicalPath` 只给 iCloud 容器里的文件算了键；原来属性上的注释写的是「iCloud 工作区与独立外部单文件」，原地打开的外部文稿其实没有键（`buildSnapshot` 里登记的引用不算键），所以它们不看实时元数据。注释改成了实际的样子，行为没动。
    - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MarkdownCore` 299/299（新增 13 条）；`MDMdEModelTests` 187/187（新增 16 条），连跑 3 轮都是 187/187。界面回归用例两条各通过一次（`testFilePanelContextShareAndPlusMenuCreatePrompt`、`testRenameRightAfterCreateKeepsLatestText`；跑它们是为了让正式的 iCloud 接线和文件树走一遍，这次没有出现等不到 App 空闲的现象）。Debug（含 UI 测试目标）、Release 模拟器构建各在全新的构建目录里从头构建，零警告（Debug 的日志里唯一一行带 warning 的是 `appintentsmetadataprocessor` 自己的提示「没有依赖 AppIntents」，不是编译警告），Release 包抽查通过。没有界面改动；`verify.mjs`、语言服务的测试没有重跑（没改 `src/`），iPad 上没有跑。模拟器里没有真的 iCloud 文件：用例里的下载是注入的假下载，实时元数据是手工给的，真文件上的下载、徽标和文件面板流不流畅记进了第六节，**未验证**。规则记在 `docs/decisions.md` ADR-007「2026-12-16 补：iCloud 文件的同步状态收成一个值，并发下载的去重单独成一个类型」。
  - **现状（已核对）**：`inFlightDownloads` 和 `activeDownloadPaths` 一起增减，每次变了要调 `rebuildFolderDownloadSummary()` 重算 `folderSyncStatusByPath`、`foldersWithDownloadableItems`，在 `ensureDownloaded` 里手工保持（新建下载时一处，下载结束的任务里一处）；`applyMetadataAvailability`、`applyScanSnapshot` 末尾也各调一次。下载成功、失败还要回头改扫描结果里的两张表（`placeholderURLByLogicalPath`、`diskAvailabilityByLogicalPath`）。
  - 同一路径并发下载的去重（共享底层任务，等待的人全部取消才取消它）不依赖别的状态，可以先单独拆成一个类型，它和文件索引之间靠「成功」「失败」两个通知连着。现有用例覆盖到哪些，未核对。
- **3E-4：`WorkspaceStore` 里外部文件夹的挂载表收成一个子对象**（改设计）。位置：`WorkspaceStore.swift`「外部文件夹的挂载表」一节，339 行。
  - **结论（2026-12-16，已完成，`518d16f`）**：挂载表收成了一个类型，`WorkspaceStore` 只持有它；挂载、重新授权改成等扫描完再换列表（作者定的那一处行为改动），别的外部行为没改。`WorkspaceStore.swift` 从 1,117 行到 877 行，「外部文件夹的挂载表」一节从 339 行到 122 行（改叫「外部文件夹的挂载与卸载」）。
    - **挂载表**：`ExternalFolderMounts`（`App/Sources/Model/ExternalFolderMounts.swift`，一个类，241 行）。原来的三份记录收在里面，都是它私有的：存进偏好的书签（`saved`）、解析出来的工作区记录（`records`，外面只读，合成工作区列表用）、正占着的安全作用域（`scopes`）。改表只有三个入口：`reload()`（原 `reloadExternalWorkspaces`，把书签重新解析一遍，占着的作用域全部放掉重来）、`mount(_:canonical:access:replacing:)`（原 `mountExternalFolder` 里决定用哪个 ID、更新书签和记录的那一段，返回工作区 ID）、`unmount(_:)`；另有 `beginAccess(to:)` 交出对用户选的地址的一次访问。读书签、存书签和三个只有它用的小辅助（显示名、目录读不读得了、做记录）跟着搬了进去，存取格式和偏好的键没变。它不知道工作区列表和文件索引。
    - **`WorkspaceStore` 里留下的**：`private let externalMounts`，和「外部文件夹的挂载与卸载」一节的四个函数。`mountExternalFolder` 留着表以外的事：这个地址能不能挂（App 自己的文稿目录、自己的 iCloud 容器、别的云盘，这一段没动），表改完以后重新扫描，报改名、取返回的记录；`unmountExternalWorkspace` 调 `unmount`、清附件设置、换列表、重新扫描；`consumeShiftedWorkspaceNames`、`recordShiftedExternalWorkspaceNames` 没动（它们比的是列表里的名字，挂载表不知道）。`deinit` 删了。存储属性的写入没有为了收而放开的；放开成 `internal` 的只有一个不碰状态的静态函数 `hasGitDirectory(at:)`（挪到了 `+Coordinator`，合成列表和挂载表都用）。
    - **安全作用域的配对靠凭据，没有另起「放进、取下、全部取下」的小类型**（和下文「能先收的」写法不同）：用了现成的 `SecurityScopedFileAccess`（建的时候开始访问、释放的时候结束，文稿会话和扫描原来就用它），挂载表按工作区 ID 存凭据，只放开始成功了的。取下就是把凭据丢掉（字典置空、清空、换成另一份，或者整个对象释放），访问跟着结束，所以下文说的三个操作就是字典本身的操作。挂载函数开头那一次访问也是一张凭据：书签解析不回来、要直接用用户选的地址时，把同一张凭据存进表里；否则函数返回时它自己结束。原来八处手工的结束访问（`reloadWorkspaceList` 一处，`mountExternalFolder` 里五处，`unmountExternalWorkspace` 一处，`deinit` 一处）和 `transferredScopeToStore` 标记都没有了。
    - **开始、结束访问和书签做成了可以注入的**：`SecurityScopeSystem`（`WorkspaceStoreTypes.swift`，四个闭包：开始访问、结束访问、做书签、解析书签），正式运行用 `.live`，`WorkspaceStore.init(securityScope:)` 传给挂载表；`SecurityScopedFileAccess` 多了一个带 `system:` 的初始化。测试里换成记账的 `FolderAccessLedger`（`App/Tests/FolderAccessLedger.swift`，`ExternalFolderMountTests` 和 `WorkspaceListTests` 共用）：每个地址记着开始了几次还没结束，结束一个没在访问的地址记成对不上账；书签照常用系统的，另外能让某个文件夹做不出书签、让已经做出的作废、让解析报过期、让开始访问失败。
    - **模拟器上实测，和 3D 小节按文档推的不一样**：iOS 27.3 模拟器上，App 临时目录下的文件夹直接开始访问返回 true，做成书签解析回来以后开始访问也返回 true。所以 3D 小节和下文「现在的用例走不到这一段」不对：配对的代码原来就走得到，只是开始、结束的次数从外面数不出来，配没配上没法核对。另外量到：同一个文件夹先后做的书签逐字节一样（账本给每份书签缀了序号，才分得清存下来的是哪一次做的）；文件夹删掉以后书签解析报错。记进了 `docs/pitfalls.md`「剪贴板、拖放与文件」。真机上未验证。
    - **`mountExternalFolder` 的分支，走得到的是六个，不是七个**：
      - 做得出书签的三个：这个目录已经挂着（重复挂，或者重新授权时选中了另一个已经挂着的目录）就续上它的书签，等重新授权的那一个取下；替某个工作区重新授权就把它的书签换成新的，ID 不变；都不是就新挂。然后存进偏好、整张表重新解析；刚做的书签解析不回来而选的地址读得了，这次运行直接用选的地址。
      - 做不出书签的三个：已经有工作区指着这个目录就地更新（重新授权时选中的是另一个，就把等重新授权的那一个连书签取下）；否则新加一条，或者替等重新授权的那一个换地址。读不了的报错。（3E-6 第 6 件删了这三个，做不出书签就不挂，`31b3608`。）
      - **删掉的第七个**：原来做得出书签时的第三个分支「表里有记录指着这个目录、它又有书签，就续它的」。它排在「已经挂着的另一个」和「重新授权」之后，走到它说明前两个都没中；而它找到的那条记录，要么不是要重新授权的那一个（那第一个分支就中了），要么就是（那第二个分支就中了）。走不到，删了。
      - 两处多余的结束访问也去掉了（做得出书签、并进另一个工作区时，和卸载时）：紧跟着的重新解析会把占着的全部放掉。
    - **3E-2 留下的那件事做了：挂载、重新授权时列表不先换。**`mountExternalFolder` 改完挂载表只调 `rescanAllWorkspacesAsync()`，列表和文件索引一起换上，新文件夹连同里面的文件一起出现。`applyWorkspaceListThenRescan` 没有了，卸载里换列表的那一句写在 `unmountExternalWorkspace` 里，卸载的先后没有动。
      - 下文「施工时核对」的那种情形有用例（`testWorkspaceBeingMergedAwayStaysAsANeedsReauthRowUntilTheScanLands`）：重新授权时并进了另一个工作区的那一行，扫描回来之前还在列表里，仍然是等重新授权的样子，没有地址、不占安全作用域。
      - 读代码另外核对的：挂载表改完到扫描套上之间，列表里别的外部文件夹的地址还是重新解析之前拿到的那一份（文件索引里的也是，原来就这样）；访问是按路径给的，重新解析时每个文件夹都重新开始访问了，旧地址照样读得了。模拟器上的用例都过，真机未验证。
    - **先补的用例**：
      - `App/Tests/ExternalFolderMountTests.swift`，15 条。钉住原来就有的行为的 14 条：新挂（占一次，退出再打开还在、ID 不变）、重复挂（不挂第二份、书签续成新的；替一个本来能用的工作区重新选它自己的目录也一样）、重新授权（ID 和按 ID 记的附件设置不变，选的文件夹换了名字就跟着改名并报给上层）、重新授权时选中另一个已经挂着的目录（并成一行；两个同名时剩下的那个顶上名字）、书签解析不回来（这次运行直接用选的地址，下次启动等重新授权）、做不出书签（只这次运行里有；读不了的报错）、做不出书签时选中已经在表里的工作区（四种）、做不出书签的文件夹在下一次重新解析时掉了（现在的行为，见下；做不出书签的这三条 3E-6 第 6 件改写了）、卸载（放掉这一个、别的还占着、书签和附件设置清掉、等重新授权的那一行也能移除）、卸载的先后（列表马上换、索引随后）、拿不到安全作用域的地址（照样挂、不去结束）、过期的书签（访问得了就重做一份存下来）、App 自己文稿目录里的文件夹不挂。每条在各个停下来的时刻核对账本：占着的正好是列表里解析成功的外部文件夹各一次，存储对象释放以后一个不剩，没有对不上账的。第 15 条是上面那条改了的行为。
      - `WorkspaceListTests.testRescanSwapsListAndIndexTogether` 加了六步（新挂两个同名的、再挂一个时发现第一个的书签失效、重新授权时选了另一个文件夹、又挂一个、重新授权时选中已经挂着的），观察的条件也加了一条：列表里能用的工作区，索引里记着的根目录就是它的地址，等重新授权的索引里没有地址。原有的十步在新条件下照样对得上。
      - **在旧实现上怎么跑的**：旧实现没有注入口，原样跑不了这些用例。先在旧实现上只把十几处系统调用换成注入的闭包（一共十三处：开始访问两处、结束访问八处、做书签两处、解析书签一处，逻辑一行没动），在这上面跑：钉住原来行为的 14 条全部通过（另连跑 5 轮，70/70）；改了行为的那一条不过；`testRescanSwapsListAndIndexTogether` 也不过，原有的十步都对得上，新加的六步每一步列表和索引都对不上。收完以后 19 条全部通过。
      - 现有用例覆盖到哪些（下文「没有逐条读」的，这次逐条读了）：别的测试文件里的挂载都是新挂，或者走的是「App 自己的目录不挂」「别的云盘不挂」「iCloud 云盘关着不挂」；重复挂、重新授权、做不出书签原来一条都没有。
    - **反向核对**：在收完的实现上逐处改坏 34 处，各跑一遍这两个文件的 19 条用例，每次跑完恢复（恢复以后的文件和提交的逐字节一样）。凭据 1 处（释放时不结束访问）；挂载表 27 处（重新解析 5 处：不先放掉原来占着的、开始不了的访问也当成占着、书签过期了不重做、重做了不存、解析成功的不占；做得出书签的挂载 10 处：重复挂不续书签、并进另一个时不取下等重新授权的那一个、找已经挂着的目录时不排除要重新授权的那一个自己、重新授权不沿用原来的工作区、不改显示名、不换书签、改完不存进偏好、改完不重新解析、书签解析不回来时不退回去用选的地址、退回去时不把那一次访问留下；做不出书签的挂载 6 处（随 3E-6 第 6 件作废，那一件按新写法另改坏了 9 处）；卸载 3 处；做记录 2 处；开头那一次访问不走注入的系统调用 1 处）；`WorkspaceStore` 里 6 处（挂载时列表先换上、卸载时列表不先换上、卸载不清附件设置、卸载不改表、启动时不解析书签、合成列表不看挂载表）。34 处都有用例报错。
    - **读代码看到的**（**未验证**，都没有改）：
      - 做不出书签、只在这次运行里挂着的文件夹，下一次整张表重新解析的时候（再挂一个、卸掉一个、重新授权一个）就从列表里掉了：重新解析只认存下来的书签。原来就这样，用例 `testFolderMountedWithoutABookmarkIsDroppedWhenTheTableReloads` 钉的是现在的行为。真机上什么时候会做不出书签没有查过；要不要改由作者定。**作者 2026-12-16 定改：做不出书签就不挂，见 3E-6 第 6 件。已改（`31b3608`）。**
      - 做不出书签、替等重新授权的那一行选了新地址：这次运行里它能用、排到最后，存下来的旧书签没变，下次启动它又等重新授权。原来就这样。3E-6 第 6 件改完以后没有这种情形（重新授权时做不出书签就报错）。已改（`31b3608`）。
      - `reload()` 在主线程上逐个解析书签、看目录读不读得了，读不了的时候最后会在主线程上做一次协调读取（`isDirectoryReadable`）。原来就这样；外部文件夹多、或者在很慢的文件提供器上时，挂载、卸载那一下卡不卡没有量过。
      - 每次重新解析都把所有外部文件夹的访问放掉再重新开始，中间有一小段没有占着。开着的文稿各自另拿着一份访问，后台的扫描也各自另拿一份，读代码没有看到会在这一小段里断掉的地方；真机上没有验证。
      - 两次挂载（或一次挂载、一次卸载）叠在一起时，`lastShiftedWorkspaceNames` 只留后做完的那一次的改名。原来就这样；界面上要在第一个文件夹还没扫完时再选一个才碰得到。
    - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MDMdEModelTests` 202/202（新增 15 条），连跑 3 轮都是 202/202。界面回归用例两条各通过一次（`testFilePanelContextShareAndPlusMenuCreatePrompt`、`testRenameRightAfterCreateKeepsLatestText`；跑它们是为了让正式的接线和文件树走一遍，后一条的删除步骤执行了，这次没有出现等不到 App 空闲的现象）。Debug（含 UI 测试目标）、Release 模拟器构建各在全新的构建目录里从头构建，零警告（Debug 的日志里唯一一行带 warning 的是 `appintentsmetadataprocessor` 自己的提示），Release 包抽查通过。没有界面改动；`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`），iPad 上没有跑。模拟器里的安全作用域是换成记账的假调用核对的，真的文件提供器、真的安全作用域只有真机上有，**未验证**。规则记在 `docs/decisions.md` ADR-007「2026-12-16 补：外部文件夹的挂载表收成一个类型……」，真机项记进了第六节，未验证。
  - **现状（已核对）**：`savedBookmarks`（存进偏好的书签）、`externalWorkspaces`（解析出来的工作区记录）、`scopedURLs`（正占着安全作用域的根目录）三份由 `reloadWorkspaceList`、`mountExternalFolder`、`unmountExternalWorkspace` 改。`scopedURLs` 里每放进一项都配着一次 `startAccessingSecurityScopedResource()`，拿出来时调 stop：`reloadWorkspaceList` 里整表清掉重建，`mountExternalFolder` 里四处手工配对（两处取下被替换的、两处换成新的，另有函数开头的 start 和没交给存储对象时的 stop），`unmountExternalWorkspace` 一处，`deinit` 一处。读代码没有发现漏配的。
  - **能先收的**：`scopedURLs` 收成一个小类型（放进、取下、全部取下三个操作，取下时一定 stop），开始和结束访问做成可以注入的，模拟器上才测得到配对；现在的用例走不到这一段（见 3D 小节）。`mountExternalFolder` 里决定用哪个 ID、更新书签和记录的七个分支，收之前要先有用例：新挂、重复挂同一个目录、重新授权、重新授权时选中了另一个已经挂着的目录、拿不到书签的情形。现有的只有 `testUnmountingDuplicateExternalWorkspaceReportsShiftedWorkspaceName`、`testMountExternalFolderHandlesNestedLocalDocumentsAndEmptyICloudContainer`，和别的用例里顺带挂载的几处（没有逐条读）。
  - **3E-2 留下的一件事（作者 2026-12-16 定：只改挂载，在这一项里做；卸载不改）**：挂载、卸载时工作区列表先换上、文件索引等扫描完才换（`applyWorkspaceListThenRescan`），中间那一小段两边对不上。
    - **挂载改成直接等扫描**：`mountExternalFolder` 改完挂载表以后不再先换列表，只调 `rescanAllWorkspacesAsync()`，新文件夹连同内容一起出现，不再先露一个空行。这是作者点了头的行为改动，只有这一处。挂载开头记的 `previousExternalNamesByID`、收尾的 `recordShiftedExternalWorkspaceNames` 和返回的记录，读的都是扫描回来以后的 `workspaces`，不受影响（3E-2 读代码核对过）。
    - **卸载不改**：仍然先放掉安全作用域、马上从列表里拿掉、索引随后跟上。改成一起换就要把放掉作用域挪到扫描之后，不然卸掉的文件夹会带着已经失效的权限在列表里多留一个扫描的时间；这一步不做。`applyWorkspaceListThenRescan` 到时只剩卸载一个调用方，可以并进 `unmountExternalWorkspace`。
    - **施工时核对**（读代码推的，**未验证**）：重新授权时选中了另一个已经挂着的目录，被并掉的那一个会在列表里多留一个扫描的时间。它本来就是打不开、等重新授权的一行，没有占着安全作用域，应该没有失效权限的问题；写用例时带上这种情形。
    - **用例**：3E-2 的 `WorkspaceListTests.testRescanSwapsListAndIndexTogether`（像界面那样看着列表和索引）现在不含挂载；加上挂载、重新授权这几步，先在改之前的实现上确认对不上，改完对上。卸载仍然不放进这一条。同一个文件里「扫描进行中挂载、卸载」和「列表里有什么」两条可以直接用。
- **3E-5：几处小的重复**（都已核对；一个会话做完）：
  - **结论（2026-12-16，已完成，`f799987`）**：下面三处各并成一份，另外两个同一种写法的新建入口一起并了；外部行为没改。`WindowModel+FileOperations.swift` 从 720 行到 688 行，`WindowModel+Search.swift` 从 330 行到 325 行，`WindowModel.swift` 从 711 行到 730 行（多的是收进来的三个方法和注释）。
    - **新建的入口**：计划记了三个：文件面板「＋」用的 `requestCreateFromFileTreeToolbar`，建到本机根目录、iCloud 根目录的 `requestCreateInLocalWorkspaceRoot`、`requestCreateInICloud`（分区空着时的入口用，长按根目录下的文稿时「在此目录…」也用）。另外两个 `requestCreateDocument(in:)`、`requestCreateFolder(in:)` 是同一种写法（收键盘、按种类取不重名的建议名、弹命名框，只是种类写死了），一起并了：长按菜单「在此处…」「在此目录…」建到文件夹里用它们，起始页的「新建文稿」不给文件夹，落在当前文稿所在的文件夹或者默认位置。五个入口现在都调私有的 `requestCreate(_:at:showsLongPressHint:)`，各自只给目标位置和要不要提示长按；后两个从文件下半截挪到前三个旁边，补了注释。iCloud 的入口照旧先看容器可不可用，不可用不弹。
      - 唯一的先后差别：目标位置现在作为参数在收键盘之前算，原来在之后。读代码核对过：`dismissKeyboard()` 只发 `resignFirstResponder`，失去焦点时的处理（`WorkspaceShell` 里清掉记着的编辑区）不碰当前文稿、默认新建位置和 iCloud 可用与否，先算后算结果一样。
    - **挪到根目录以后的收尾**：`applyMovedToICloudRoot`、`applyMovedToLocalRoot` 并成 `applyMovedToRoot(_:in:)`，展开哪个分区作参数。两个入口 `moveToICloudRoot`、`moveToLocalRoot` 没有并：它们差在调存储对象的哪个函数，并起来要把那个操作当闭包传进去，省下的只是 `do`/`catch` 的架子。
    - **文稿会话的三个回调**：`documentSession(for:)` 开头先建好打开链接、轻提示、保存失败三个局部闭包，「远端已删、还留着的会话重新登记」和「新建会话」两处共用，闭包本身一字没改。会话里存回调的 `DocumentSession.WindowCallbacks` 是会话私有的结构体，没有拿出来给窗口传：放开它要改 `DocumentSession`、`DocumentSessionPool` 的接口和它们的测试，超出这一项。
    - **全局替换的统计**：按 3B 收 `isSavingBeforeClose` 的办法，`isPreparingGlobalReplace`（改成 `private(set)`，地址栏要读）和 `globalReplaceTask`（改成私有）都在 `WindowModel.swift` 里，只经「给扩展文件用的窗口状态」一节的 `beginGlobalReplacePreparation(_:)`、`endGlobalReplacePreparation()`、`cancelGlobalReplacePreparation()` 一起改；最后一个原来在 `WindowModel+Search.swift`，挪了过来，地址栏照旧调它。统计的任务建好以后才交给 `begin`；任务在主线程上，`prepareGlobalReplace` 返回之前不会开始跑，所以不会先 `end` 后 `begin`。取消了的任务不再碰这两样（作废时已经清掉，这时可能已经开始了新的一次统计），和原来一样。（同日补：作者定把全局替换整个去掉，这一段说的代码连同下面两条子项随之删了，见本小节末尾「作者看过以后定的」。）
      - 没有改成「只存任务，标记看任务在不在」：那样任务就得是被观察的属性（标记要被观察，地址栏靠它让「全部替换…」点不了、显示「正在统计替换范围…」），而 `deinit` 要取消这个任务。现在的 `deinit` 不在主线程隔离里，在那里只读得了 `@ObservationIgnored` 的属性，读不了被观察的（用 `swiftc` 单独写了一段同样设置、默认隔离 MainActor 的代码核对过，会报错）。改成 `isolated deinit` 读得了（仓库里另有四处这样用：`SharedAppStore`、`CloudPreferencesSync`、`ICloudSyncService`、`FolderPickerPresenter`），但那是改整个窗口模型释放时的隔离（按 SE-0371，在主线程上释放的照旧当场执行，在别的线程上释放的要排到主线程上再执行），超出这一项；所以照 3B 收 `isSavingBeforeClose` 的写法，仍存两样，由方法守着。
      - 「后台任务的句柄」那段注释从「下面三个」改成「下面两个」：剩下的 `textSearchTask`、`pendingQuickLookTask` 没有要守的不变量，没动。
    - **先补的用例**（`WindowModelTests`，7 条，这几处原来都没有直接的测试）：新建的五个入口各给的目标位置、建议名和长按提示（目标位置里已有同名的，建议名往后排；文件面板的入口落在「斟酌笔记」里，没给文件夹的落在当前文稿所在的文件夹里）；iCloud 用不了时 iCloud 的入口不弹，文件面板的入口回落到本机；挪到 iCloud、本机根目录以后标签页跟着改、只展开目标那个分区、滚到挪过去的第一项、它是根文件夹就展开；挪了一半出错时，已挪过去的照样收尾，报「移动失败」；两个窗口开同一篇时，提示交给指名的窗口、链接交给编辑器所在的窗口（带着出自哪一篇、开不开新标签页）、保存失败交给最近取过编辑器的窗口，原件在别处删掉以后第三个窗口取到的还是这个会话，提示和链接交给它；全局替换统计中的标记开始、结束都通知观察者，统计中再点一次不另起，统计完交出的文件和处数对，一处没有就提示；作废（重新开始、改要找的字、离开地址栏）以后不交结果、不出提示。在旧实现上 7 条全过，连跑 10 轮 70/70。（同日补：全局替换的两条随全局替换删了，剩 5 条。）
    - **反向核对**：在改完的实现上逐处改坏 17 处，各跑一遍这 7 条，每次跑完恢复（恢复以后的文件和提交的逐字节一样）。新建 5 处（不传长按提示、建议名不分种类、iCloud 的入口建到本机根目录、iCloud 的入口不看容器、「在此处」不认给的文件夹）；挪到根目录 3 处（不看分区、挪了一半出错时展开错的分区、不展开挪过去的根文件夹）；回调 3 处（远端已删的会话不登记回调、保存失败不弹框、链接不带开不开新标签页）；全局替换 6 处（开始不置标记、统计完不清标记、作废不取消任务、作废不清标记、取消了的任务照样交结果、统计期间又点一次照样另起）。17 处都有用例报错。「不看分区」头一次改错了地方（同一句先出现在 `revealExternalDocument` 里），没有报错，改到 `applyMovedToRoot` 里重做以后报错。（同日补：全局替换的 6 处随之作废。）
    - **读代码看到的**（**未验证**，都没有改，要不要删、要不要并由作者定）：
      - `WindowModel+FileOperations.swift` 里的 `createDocument(in:named:)`、`createFolder(in:named:)` 没有调用方（命名框走的是带 `at:` 的那两个）。**作者同日定删，已删（`9d87132`）。**
      - 存储对象一侧，`WorkspaceStore+MoveCopy.swift` 的 `moveToICloudDocumentsRoot`、`moveToLocalDocumentsRoot` 大半相同（各五十来行），只差目标目录、挪进 iCloud 之前查 `.git`、文稿挪过去以后的路径写法。和这一项是同一种重复，不在计划列的范围里。**作者同日定：不急，先不并。**以后要并，按 3E 的规矩单独成一项，先补用例：两个方向各自挪到一半出错，以及下载以后才发现 `.git`（`ICloudSyncTests` 里现有的只测了开头那一次检查）。
    - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MDMdEModelTests` 209/209（新增 7 条），连跑 3 轮都是 209/209，没有编译警告。界面回归用例五条各通过一次（`testFilePanelContextShareAndPlusMenuCreatePrompt`、`testRenameRightAfterCreateKeepsLatestText`、`testFileTreeSectionsAndToolbarMenu`、`testNamingAlertWithSoftwareKeyboardAtMediumHeight`、`testNamingAlertWithSoftwareKeyboardAtFullHeight`；跑它们是为了让新建的入口和命名框在正式的界面里走一遍；改名那条的删除步骤执行了，两条命名框的用例没有跳过）。Debug（含 UI 测试目标）、Release 模拟器构建各在全新的构建目录里从头构建，零警告（Debug 的日志里唯一一行带 warning 的是 `appintentsmetadataprocessor` 自己的提示），Release 包抽查通过。没有界面改动；`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`），iPad 上没有跑。两个窗口同开一篇的回调、地址栏统计期间的样子只有模型测试，真机未验证（第六节）。没有新规则，`docs/decisions.md` 没有记。
    - **作者看过以后定的（2026-12-16，同日）**：
      - **全局替换整个去掉**（`5d7c5a4`）：地址栏全文搜索（`%`）结果上面的「替换…」、展开的替换栏（「替换为」输入框、「全部替换…」、统计中的转圈）和「替换N处？」确认框都去掉了，「找到N处」那一行和全文搜索本身不变；当前文稿里的查找、替换是系统的查找交互，不受影响。
        - 一起删掉的代码：`WindowModel` 里的统计和确认（`prepareGlobalReplace`、`confirmGlobalReplace`、计数函数、统计中的标记和任务连同 3E-5 刚收的三个方法、`PendingGlobalReplace`、弹窗互斥里的一项），`WorkspaceShell` 的确认框，会话池里只有它用的 `withBusyPaths`。
        - 留着的：`DocumentSession.applyExternalBatchReplacement`（整篇换文字、标脏、排自动保存）和编辑器里记进撤销栈的 `applyBatchReplacementPreservingUndo`。测试里有 38 处拿前者模拟一次编辑，换掉要动这些用例；两处的说明改成了「整篇换文字」。
        - 用例：`WindowModelTests` 删了统计的两条和两个只有它们用的工具函数；`WindowPendingRequestTests` 里「新建、找不到的链接、全局替换不动」那条去掉全局替换的部分，「回答时只报错」那条改名 `testStaleCreateRequestFailsCleanly`、只测新建；`DocumentSessionWindowTests` 里整篇换文字那一段只改了说明和示例文字；`ICloudSyncTests` 改了一句注释。
        - 文档：`docs/scope.md`（全局那一行改成只查找，另加一行划掉的「替换（全局）」）、`docs/safari-tabs.md`「地址栏」一节、`docs/decisions.md` ADR-006 末尾的补记，ADR-006、ADR-007 里提到全局替换的四处各加了一句。
      - **两个没有调用方的新建函数删了**（`9d87132`）。
      - **存储层挪到根目录的两个函数**：不急，先不并（见上面「读代码看到的」）。
      - **验证**（iOS 27.3 模拟器）：删两个新建函数以后，`MDMdEModelTests` 209 项里 208 项通过；没过的是 `EditorInteractionTests.testFormatBarDoesNotHijackWebImagePasteWhenTextIsSelected`，等异步粘贴超时（这条用例等 3 秒，那次用了 3.46 秒，是刚重新构建完的第一轮），单独连跑 10 次都过，和删除无关（删掉的函数没有调用方）；等的时间在冷启动时偏紧，没有改。去掉全局替换以后 `MDMdEModelTests` 207/207（iPhone 13 mini；删了两条）。地址栏全文搜索在 iPhone 13 mini 竖屏、横屏和 iPad Pro 11 英寸（M5）横屏、竖屏模拟器上截图看过，结果上面只剩「找到N处」（用 `MDMdEScenarioTests` 的脚本截的；iPhone Duo 作者定不看）。Debug（含 UI 测试目标）、Release 模拟器构建从头构建零警告，Release 包抽查通过。真机未验证。
  - `WindowModel+FileOperations.swift`：`applyMovedToICloudRoot` 和 `applyMovedToLocalRoot` 只差展开哪个分区；`requestCreateFromFileTreeToolbar`、`requestCreateInLocalWorkspaceRoot`、`requestCreateInICloud` 三个入口只差目标位置。
  - `WindowModel.swift`：`documentSession(for:)` 里打开链接、轻提示、保存失败三个回调写了两遍。
  - `WindowModel+Search.swift`：`isPreparingGlobalReplace` 和 `globalReplaceTask` 是手工保持一致的一对，和 3B 收掉的 `isSavingBeforeClose` 是同一种写法。
- **3E-6：行为修正（作者 2026-12-16 定做，放在 3E 最后；3E 里唯一改外部行为的一项）**。2026-12-16 把 1A–3E-2 施工时记下的「看到但没有改的」「待作者确认」统一过了一遍，对照代码核对以后挑出下面五件：前三件是缺陷，后两件是作者选的设计改动，整块删掉 3E-1 刚收拢的两样补偿逻辑。同日 3E-4 做完以后，又从它记下的「读代码看到的」里定了第 6 件（也是设计改动，删掉一条退路）。函数名、行数以 `1b454b6` 为准（第 6 件以 `62b5f85` 为准），3E-4、3E-5 做完以后按符号名找。
  - **怎么做**：和 3E 前面几项不同，这一项改的就是外部行为。每件先写用例，在现在的实现上复现要改的表现（第 4、5、6 件是先钉住现在的表现，改完按新行为改写），再改，各一个独立提交。按编号一件一件做，不并行；一个会话做不完就停在两件之间，下一个会话接着做。动到界面的（第 2 件的提示框、第 4 件的灰色收藏、第 5 件的提示框、第 6 件的报错）在 iPhone、iPad 横竖屏看过截图，用词截图给作者定。
  1. **iCloud 中途用不了、换 Apple 账号时，保住没存进去的字**（3C 记过，未验证）。1B 定了「原件没了还有改动，不替用户放弃」，这是剩下的唯一一条悄悄丢字的路。
     - **现状（已核对）**：`SharedAppStore.handleICloudStateChange` 在状态落定（不是连接中）时调 `pruneStalePathsAfterICloudResolution()`，各窗口的 `pruneStaleICloudTabs()` 把索引里已经没有的云端文稿换成起始页，只跳过 `wasDeletedRemotely` 的会话，不看有没有没存的改动；接着 `pruneAllUnusedSessions()` → `DocumentSessionPool.pruneUnused` → `closeAndRemove` → `closeDocument()`，存不进就返回 false，会话留在池里，没有标签页指着它，用户看不到也取不回。换账号走 `handleICloudIdentityChange()` → `DocumentSessionPool.forceCloseOrDiscard(at:)`：先 `closeDocument()`，存不进就 `discardAndCloseDocument()` 放弃。
     - **碰上的机会不大**：退出 iCloud、换账号都要先去「设置」，App 进后台时 `flushAllSessionsWithBackgroundTask()` 会先把文稿存一遍；只有之前存盘已经在失败，或者状态变化时正在打字，才会丢。
     - **读代码推的（未验证）**：换账号以后容器在本机的路径可能还是同一个（系统换的是里面的内容）。`forceCloseOrDiscard` 先调的 `closeDocument()` 在有没存改动时会按原路径写盘，新账号的容器里正好有同名文件的话，旧账号的字会写进新账号。下面的改法不再按原路径写。
     - **改法**：
       - iCloud 用不了（状态落定，不是可用）：有没存改动的云端会话，在 `pruneStalePathsAfterICloudResolution()` 之前先锁住，照 1B 的做法：停自动保存，标签页留着，横幅说明，离开时弹补救框（存一份到斟酌里 / 放弃改动 / 取消），另存成功之前会话一直留着。`pruneStaleICloudTabs` 本来就跳过 `wasDeletedRemotely` 的会话，差的只是先标记。横幅和补救框说的是 iCloud 用不了，不说成「已在别处被删除」；是给 `markDeletedRemotely()` 加一个原因，还是另起一个状态，施工时定。没有改动的会话照旧换成起始页、关掉。
       - 换账号：旧账号的会话留不住。有没存改动的先 `saveCopyOfCurrentText(into: store.externalDocumentsFolderURL)` 另存一份到本机「外部文稿」，再放弃，不按原路径写盘；另存了几篇就提示一次（用词施工时定，大意是「换账号前没存进去的改动另存到了“外部文稿”」），另存失败的写明是哪几篇。没有改动的照旧关掉。
     - **用例**：iCloud 变成不可用时，有改动的云端会话：标签页还在、会话没关、不再自动保存；关这个标签页弹补救框（原因是 iCloud 用不了），「存一份」以后「外部文稿」里有这段文字；没有改动的会话照旧换成起始页并关掉。换账号时有改动的会话：「外部文稿」里有一份，原路径上的文件内容没变，会话从池里拿掉，提示置上。存盘失败在测试里怎么造（删掉容器目录、改成只读，或者注入写盘失败），施工时看哪种走得通。
     - **结论（2026-12-16，已完成，`3262bb9`）**：两条改法都做了，在一个提交里，详见 `docs/decisions.md` ADR-007 末尾「2026-12-16 补：iCloud 中途用不了、换 Apple 账号时，保住没存进去的字」。施工时定下、和上文写法不同或多出来的几处：
       - **加原因，不另起状态**：`DocumentSession.wasDeletedRemotely` 换成 `detachment`（`Detachment?`：`.deletedRemotely` 原件在别处被删或移出工作区，`.iCloudUnavailable` 有没存改动时 iCloud 用不了了），原来看 `wasDeletedRemotely` 的三十来处都改看 `isDetached`；`detach(_:)` 永久锁写盘、停自动保存，`markDeletedRemotely()` 留着、转到 `detach(.deletedRemotely)`。这三十来处的意思都是「和原件断开了、只留着给用户另存或放弃」，另起一个状态就要每处写两个条件，漏一处就是一条写回原件的路。跟着改名的：`MarkdownDocument.markDeletedRemotely()` 改叫 `lockWritesPermanently()`（写盘状态里的 `deleted`、`markDeleted()` 改叫 `permanentlyLocked`、`lockPermanently()`），`WindowModel.closeDeletedDocumentTab` 改叫 `closeDetachedDocumentTab`。
       - **给第 2 件的原因**：`PendingUnsavedClose.Reason` 加了 `.iCloudUnavailable`，`DocumentSession.unsavedCloseReason` 按 `detachment` 给。第 2 件让 `closeSessions(under:)` 带回原因时直接用 `unsavedCloseReason`，四种原因（存不进、有冲突没处理、原件没了还有改动、iCloud 用不了）都在这一个枚举里。这一件没有动 `closeSessions(under:)` 的返回和 `FileOperationBlocked.unsaved` 的提示：被 iCloud 用不了锁住、还有改动的会话同样挡住文件操作（原来就对断开的会话这样做），提示仍是「有改动存不进去……」那一句。
       - **一旦断开就不再接上**：iCloud 恢复以后也不放开写盘。断开期间原件可能已经被别的设备改过，接上就要和磁盘上的版本另判一次，用户手上已经有另存、放弃两条路；横幅说明里写了「iCloud恢复以后这篇也不会再写回原文件」。已经断开的不改原因，先到的为准。
       - **只锁开在标签页上的**：上文写「有没存改动的云端会话」。锁住的会话没有标签页指着的话，修剪时会被直接放弃（`closeAndRemove` 对断开的会话一律放弃，1B 的写法），反倒丢字；所以只锁开在某个窗口标签页上的（`SharedAppStore.detachUnsavedICloudSessionsShownInTabs()`）。没有标签页指着又有改动的会话正常走不到（离开时存不进会弹补救框，标签页留在原页），照旧不管。
       - **锁两次**：`handleICloudStateChange` 一开头先锁一次（自动保存马上停，不等重新扫描），重新扫描完、`pruneStalePathsAfterICloudResolution()` 之前再锁一次（扫描期间才打的字）；第二次和换标签页之间没有 `await`。
       - **没有改动的会话**：上文写「照旧换成起始页、关掉」。核对下来原来就不是马上关：标签页换成起始页以后，会话照 `pruneUnused` 的规矩留在非活跃缓存里（载入完的最多 6 个），这一件没有改。用例断言的是标签页换掉了、会话没断开，不断言关掉。
       - **换账号**：`DocumentSessionPool.forceCloseOrDiscard(at:keepingUnsavedCopiesIn:)` 对有没存改动的会话先 `detach(.iCloudUnavailable)`（另存要等写盘，这期间排着的自动保存不能往原路径上写），再 `saveCopyOfCurrentText(into: store.externalDocumentsFolderURL)`，再放弃；没有改动的照旧存好关掉，关不掉就放弃。另存的文件名同 1B「原名 (未保存的更改 时间)」。`handleICloudIdentityChange` 有另存的就重新扫描一次（另存的那几份马上出现在文件列表的「外部文稿」里），再在 `activeWindowForIncomingURL()` 那个窗口上用 `showError` 提示一次（`SharedAppStore.accountChangeCopyNotice`），标题按有没有另存失败分两种。
       - **关页**：关掉断开了的标签页时不记进「最近关闭」，iCloud 用不了的也一样（同 1B）。横幅图标用 `icloud.slash.fill`，颜色同被删的横幅。
       - **用词（截图和用词待作者定）**：横幅标题「iCloud用不了，更改存不回去」，说明「自动保存已暂停，iCloud恢复以后这篇也不会再写回原文件。可以另存一份副本，或直接关闭标签页。」，按钮同被删的横幅（「另存副本」「关闭标签页」）。补救框标题「iCloud用不了，更改存不进“文件名”」，说明「这次的更改存不回原文件，iCloud恢复以后也不会再写回去。可以把更改另存一份放进“外部文稿”再离开。」，按钮同 1B（「存一份到斟酌里」「放弃更改」「取消」）。换账号的提示标题「未保存的更改已另存」（有另存失败的是「有更改没能保住」），说明「检测到Apple账号有变化，原账号iCloud里的文稿都已关闭。」，接着「“甲.md”“乙.md”里未保存的更改已另存一份放进“外部文稿”。」和（有失败时）「“丙.md”没能另存，未保存的更改没有保住。」，按钮「好」。模拟器没登录 Apple 账号，这三样界面上都走不到，没有截图。（2026-12-17 这几句和补救框上另存一份的按钮都按 Apple 系统 App 的口吻改写了，「用不了」换成「不可用」，换账号的说明改用 1C 的「检测到Apple账号已切换，…」，见本小节末尾「作者看过以后定的」里「新加的提示按 Apple 口吻改写」那一条；同日早上补救框四种原因的按钮都改叫「另存副本」，iCloud 恢复以后标题去掉「iCloud不可用，」，另存失败的标题改成「无法另存全部更改」，见那里「用词，2026-12-17 早上」那一条。）
       - **测试里怎么造**：iCloud 用不了是把容器解析换成返回 nil 再重新连接（落定成 `.unavailable(.containerUnavailable)`）；「容器目录没了」先把容器目录删掉再这样做；换账号直接调 `onIdentityDidChange` 再重新连接容器，和 `handleUbiquityIdentityDidChange` 的先后一样（模拟器上换不了真的身份令牌）；另存失败是把「外部文稿」改成只读（0o555）。用的是上文列的「删掉容器目录、改成只读」，没有注入写盘失败。
       - **用例和反向核对**：`ICloudUnsavedChangesTests` 4 条（iCloud 用不了；容器目录也没了；换账号；换账号时另存失败），改之前的实现上 4 条全部失败（18 处）：iCloud 用不了的两条，标签页被换成起始页、会话取不回、没有断开、写盘没锁，第一条里原件被自动保存改成了新字、补救框没有弹；换账号的两条，「外部文稿」里没有另存、原件被改成了换号前的字、没有提示。`DocumentSessionTests` 里断言 `wasDeletedRemotely` 的 9 处改成断言 `detachment == .deletedRemotely`。逐处改坏 12 处、每次跑完恢复：11 处有用例报错（两处锁都去掉、换标签页不跳过断开的会话、补救框的原因报成被删、窗口只对被删的会话绕过索引、换账号照旧按原路径存、不提示、提示不写失败的、没改动的也锁、不锁写盘闸门、另存以后按原路径关掉、另存之前不先断开；最后这一处原来没有用例报错，在换账号那条里补了「断开原因是 iCloud 用不了」的断言才报）。没报错的一处：不看标签页、有改动的云端会话一律锁上，没有标签页指着又有改动的会话正常走不到，没有补用例。两次锁只去掉其中一处的，用例里没有在重新扫描期间打字，分不出来，没有做。
       - **读代码推的**（**未验证**）：退出 iCloud、关掉 iCloud 云盘时 `ubiquityIdentityToken` 多半也变成了 nil，`ICloudSyncService.handleUbiquityIdentityDidChange` 当成账号变了，走的是换账号那条路（另存进「外部文稿」、提示），不是锁住；锁住这条路要容器解析不到而令牌还在时才走到，真机上什么操作会这样没有查过。锁住的会话只在内存里，App 被结束就没了（同 1B）。
       - **读代码看到、没有改的**（**未验证**）：被 iCloud 用不了锁住、还有改动的文稿挡住改名、移动、删除、关 iCloud 云盘时，提示仍是那一句（第 2 件改）；iCloud 恢复以后横幅仍写「iCloud用不了」（断开是永久的，用词待作者定；2026-12-17 起写「iCloud不可用，…」，作者定了横幅以它开头；2026-12-17 早上作者定恢复以后去掉前半句，横幅只写「无法保存更改」，见本小节末尾「作者看过以后定的」里「用词，2026-12-17 早上」那一条）；没有标签页指着又有改动的云端会话不锁，修剪时照旧先按原路径存、存不进就留在池里看不到；没有注册的窗口时，换账号的提示没有地方弹就不弹了；换账号以后这个提示和 1C 的「已关闭设置与收藏同步」可能接连弹，界面上没看过。
       - **验证**：（iOS 27.3 模拟器）`MDMdEModelTests` 211/211（新增 4 条），iPhone 13 mini 上连跑 3 轮都是 211/211；之前一批连跑的第一轮里 `EditorInteractionTests.testFormatBarDoesNotHijackWebImagePasteWhenTextIsSelected` 等异步粘贴超时一次（3.54 秒，刚重新构建完的第一轮，3E-5 记过的同一条），单独连跑 10 次都过。界面回归用例两条通过（`testRenameRightAfterCreateKeepsLatestText`、`testFilePanelContextShareAndPlusMenuCreatePrompt`，iPhone 13 mini，日志里「删除」那一步点到了）。Debug（含 UI 测试目标）、Release 模拟器构建各在全新的构建目录里从头构建，零警告，Release 包抽查通过。`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`）。真机、真的 iCloud、真的换账号**未验证**，要看的记在第六节。
  2. **文件操作被挡下时，说清原因，能直接打开那篇文稿**。
     - **现状（已核对）**：`DocumentSessionPool.closeSessions(under:)` 只带回第一篇关不掉的文稿路径，`withClosedDocuments` 抛 `FileOperationBlocked.unsaved(名字)`，提示是一句「“X”有改动存不进去（原件可能已被删除或移走），或者有冲突还没处理。请先处理好这篇文稿再试。」1A 本来要避免把单纯的冲突说成存不进去（1A 问题 3 改法第 3 条），最后合成了「A 或者 B」一句。挡住的那篇不一定在眼前：可能开在另一个窗口，也可能已经不在任何标签页里，只是会话还留在池里（关不掉的会话不会被修剪掉）。
     - **改法**：`closeSessions(under:)` 带回原因：有冲突没处理、存不进去、原件没了还有改动，加上第 1 件的 iCloud 用不了。`FileOperationBlocked.unsaved` 带上路径和原因，按原因各说一句。提示框加「打开这篇文稿」：本窗口已经有标签页开着这篇就切过去，没有就新开一个标签页，不动当前页。关 iCloud 云盘是在设置页里操作的，被挡下时先收起设置再打开。
     - **用例**：三种原因各挡一次删除（或改名、移动），错误带对原因和路径；「打开这篇文稿」在已开、未开两种情形下各走一遍。
     - **结论（2026-12-16，已完成，`713c581`）**：改法都做了，规则记在 `docs/decisions.md` ADR-007 末尾「2026-12-16 补：文件操作被打开着的文稿挡下时，说清是哪一篇、为什么，能直接打开它」。施工时定下、和上文写法不同或多出来的几处：
       - **原因和路径**：`closeSessions(under:)` 返回挡住的那一篇的路径和原因，原因直接取 `DocumentSession.unsavedCloseReason`（和关页的补救框是同一个）；`FileOperationBlocked.unsaved` 改成 `unsaved(path:reason:)`，路径是挡住的那一篇（操作的是文件夹时，是里面的那一篇），`blockedBy` 把这两样取出来。`PendingUnsavedClose.Reason` 加了 `nonisolated`：错误类型不随 App 默认隔离在主线程上（哪个线程都能抛、能读），带着的原因也得这样。
       - **不只走 `withClosedDocuments` 的**：拷贝、共享、在此处粘贴（拷贝的）之前先存盘的 `flushSaves(under:)` 也抛这个错（有冲突、存不进时），同样带上路径和原因。入口逐个找过：删除（含删除根文件夹）、改名、移动（含剪切后在此处粘贴、同名时选「替换」）、挪到本地或 iCloud 根目录、生成副本、在此处粘贴（拷贝的，到文件夹或根目录）、拷贝、共享、移除外部文件夹，这些在 `WindowModel` 里改用 `showFileOperationError(title:_:)`；关 iCloud 云盘在设置页里，设置页的「无法关闭iCloud云盘」提示框和它共用 `PendingErrorAlert(title:fileOperationError:)`，设置页已经收起时照旧交给主界面。一批做到一半出错的（`PartialFileOperationError`）不会是被文稿挡下，照旧。
       - **用词**（草稿，截图和用词待作者定）：标题照旧是操作名（「删除失败」「重新命名失败」「移动失败」等），按钮「打开这篇文稿」「好」。说明：
         - 存不进：「“X”有更改存不进原文件，原文件可能暂时用不了，或者没有写入权限。请先处理好这篇文稿里的更改再试。」
         - 有冲突：「“X”在别处被修改了，冲突还没处理。请先处理好冲突再试。」本机有没有改动都是这一句：要做的都是处理冲突，不说成存不进去。
         - 原件已删：「“X”已在别处被删除，里面还有没存的改动。请先把改动另存一份或者放弃，然后再试。」
         - iCloud 用不了时锁住的：「“X”里有iCloud用不了时没存回去的改动，这篇已经不再写回原文件。请先把改动另存一份或者放弃，然后再试。」用的是过去的说法：断开是永久的，实际碰上多半已经是 iCloud 恢复以后（用不了的时候 iCloud 的文件都不在列表里，操作不到它们），这时这句话照样对。
         - （2026-12-17 这四句、按钮和下面找不到时的轻提示都按 Apple 系统 App 的口吻改写了，按钮改叫「打开文稿」，见本小节末尾「作者看过以后定的」里「新加的提示按 Apple 口吻改写」那一条。）
       - **「打开这篇文稿」**（`WindowModel.openBlockingDocument(_:)`）：它就在当前页就留着；本窗口别的标签页开着它就切过去，不改那一页的显示方式；都没有、池里还有会话，就新开一个标签页（记着是从当前页开的，关掉回到原来那一页），不走 `openFile`：和原件断开的会话文件列表里可能已经没有它，`openFile` 会直接返回。会话已经不在了（这期间在别处处理掉了）：文件还在就按平常的打开走，文件也不在就轻提示「找不到文稿“X”」。窄屏都会把常驻文件面板收到最低一档。设置页开着时先把它收起（`activeSheet` 置空，和打开在同一步，不等收起的动画）。不记进「最近项目」（会话不在、走 `openFile` 的那一支照常记）。
       - **提示框开着时那一篇被改名、删掉**：在「文件」App 里改名、移动它时，提示框记着的路径跟着改（`rewriteWindowReferences`），提示框不收，说明里的名字是当时的。删掉时不动，点的时候会话和文件都不在了就提示找不到。在斟酌里改名、删除它正常走不到（会被它挡下）。
       - **用例**（新文件 `App/Tests/BlockedFileOperationTests.swift` 5 条，`ICloudUnsavedChangesTests` 加 1 条）：
         - 三种原因各挡一次：有冲突（本机也有改动）挡改名，存不进（原件改成只读 0o444，`MarkdownDocument` 拦下存盘）挡删除，原件已删还有改动挡移动它所在的文件夹；错误带对路径（文件夹里的那一篇）和原因，提示框的说明按原因写、记着那一篇，单纯的冲突不说存不进；被挡下时没动文件，三个会话都没关、字都在。
         - 别的入口：外部文件夹里一篇有冲突的文稿，移除这个外部文件夹、生成副本、拷贝、共享、在此处粘贴（到文件夹、到根目录）、挪到本地根目录，提示框都记着它，说明按原因写。
         - 打开：开在本窗口别的标签页上的切过去、不多开；就在当前页的留着；只留在池里的（在第二个标签页上开过又换走，会话留在非活跃缓存里，之后来了冲突）新开一个标签页、原来的当前页不动，显示的就是池里那个会话，冲突还在，磁盘上换了别的字也不重新读；本机没有改动的冲突，原因是 `.conflict(hasLocalChanges: false)`，说明不说存不进。
         - 开在另一个窗口的：有冲突、有没存的字的那一篇，在这个窗口新开一个标签页，是同一个会话，字和冲突都在，磁盘上的没动；原件已在别处被删、文件列表里没有它的，也照样打开。
         - 改名跟着走、找不到：提示框开着时在「文件」App 里改名（后台线程上协调移动），提示框记着的跟着改，点了切到那一页；会话和文件都没有的提示找不到、不新开。
         - iCloud 用不了时锁住的：iCloud 恢复以后删它所在的文件夹被挡下（原因 iCloud 用不了，说明里有 iCloud），在设置页里关 iCloud 云盘也被挡下、带着这一篇；打开时设置页先收起，切到它的标签页。
         - **在改之前的实现上**：改之前没有用例用到的三个接口，编译不过。在草稿目录的旧实现拷贝里只加一个测试文件，给这三个接口一个旧实现上的样子（错误的 `blockedBy`、提示框的 `blockingDocument` 给 nil，「打开这篇文稿」用用户原来能做的「从文件列表新开一个标签页打开」，即 `openFile(path, inNewTab: true)`），6 条全部失败（42 处）：错误不带路径和原因 9 处；提示框不记着那一篇 17 处；说明是原来合成的那一句 12 处（单纯的冲突也说存不进 2 处，别的入口 7 处，存不进、已删、iCloud 各 1 处）；原件已删、文件列表里没有它的打不开 2 处；设置页没收 1 处；找不到不提示 1 处。已开的切过去、只留在池里的新开一页，`openFile` 也做得到，这几处断言在旧实现上通过。
       - **反向核对**：在改完的实现上逐处改坏 23 处，各跑一遍这 6 条，每次跑完恢复（恢复以后的文件和提交的逐字节一样），23 处都有用例报错：带回原因 2 处（和原件断开的会话、关不掉的会话各报成存不进）；错误带的是操作的路径（文件夹）而不是挡住的那一篇 1 处；说明 3 处（冲突照旧说成「存不进去，或者有冲突」，原件已删、iCloud 那一种用存不进的那一句）；拷贝、共享前存盘报的原因 1 处；提示框不记着那一篇 1 处；十个入口照旧只给说明，各 1 处（删除、改名、移动、挪到本地根目录、生成副本、在此处粘贴到文件夹和到根目录、拷贝、共享、移除外部文件夹）；「打开这篇文稿」4 处（不收设置页、本窗口已有标签页开着也新开、池里的会话也走 `openFile`、找不到不提示）；改名时提示框记着的不跟着改 1 处。界面上的两个按钮（主界面、设置页的提示框）模型测试测不到，没有改坏；「挪到 iCloud 根目录」的入口没有用例，也没有改坏。
       - **读代码看到、没有改的**（**未验证**）：
         - `flushSaves(under:)` 对和原件断开了的会话：`flushSaveIfNeeded()` 一律返回 false，没有改动也挡，说明会说「里面还有未保存的更改」。读代码推的走不到：在别处被删的，文件列表里已经没有它，先报「位置已改变」；iCloud 用不了时锁住的，断开时一定有改动，另存一份也不清改动标记（`saveCopyOfCurrentText`），要等放弃才关掉。
         - 一直有新输入、补存到上限（`maxFollowUpSaves`）时 `flushSaveIfNeeded()` 也返回 false，原因按 `unsavedCloseReason` 报成存不进（关页时的补救框原来就这样）。关会话期间编辑器不能打字，走 `withClosedDocuments` 的操作碰不上；拷贝、共享前的存盘碰得上（另一个窗口一直在打字），原来报的也是那一句「存不进」。
       - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MDMdEModelTests` 217/217（新增 6 条），`-test-iterations 3` 共 651 次全过；补最后一条用例（别的入口）之前另跑过一次 216 条的 3 轮，648 次全过。界面回归用例 `testRenameRightAfterCreateKeepsLatestText`、`testFilePanelContextShareAndPlusMenuCreatePrompt` 通过（日志里改名、两次「删除」都点到了，没有新的 `MDMdE-*.ips`）；在这之前的一次，两条都在启动后第一次找界面元素时报 `kAXErrorAPIDisabled`（拿不到主窗口的无障碍信息，还没走到改过的代码），`simctl shutdown`、`boot` 这台模拟器以后重跑通过。Debug（含 UI 测试目标）、Release 模拟器构建各在全新的构建目录里从头构建，零警告（Debug 的日志里唯一一行带 warning 的是 `appintentsmetadataprocessor` 自己的提示），Release 包抽查通过。`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`）。提示框、设置页里的提示框在界面上没有看过（截图和用词待作者定）；设置页那条模拟器上走不到（没登录 Apple 账号，「使用iCloud云盘」开关是灰的），点按钮时提示框和设置页一起收起这一下的界面表现没看过。真机未验证，要看的记在第六节。
  3. **在「文件」App 里改名、移动开着的文稿，文稿页不闪**（2B 记成以后再做，`docs/pitfalls.md`「剪贴板、拖放与文件」）。
     - **现状（已核对）**：`presentedItemDidMove` 以后，`SharedAppStore.handleExternalDocumentMove(oldPath:newURL:)` 先等重新扫描完工作区，再 `migrateActiveSession`、`broadcastPathRewrite`。这期间标签页还按旧路径找会话，`DocumentSessionPool.existingSession(for:)` 因为 `matchesFile(at:)` 对不上返回 nil，文稿页闪一下，预览的网页视图换了一个；阅读位置靠 `previewStartLine(for:)` 接上，不丢。
     - **改法**：从收到移动通知到迁移完成，按旧路径仍然找得到这个会话（比如会话记下搬走之前的地址，迁移完成、判成删除、会话关闭时清掉），迁移完成后标签页跟着改到新路径，同一个会话、同一个网页视图接着用。这一小段里旧路径又被别的文件占了的情形不专门处理。
     - **用例**：`PreviewTabTests.testExternalRenameAndMoveKeepPreviewReadingPosition` 改成断言改名、跨文件夹移动前后网页视图是同一个，中间 `documentSession(for:)` 一直取得到会话。
     - **结论（2026-12-16，已完成，`e3a3f25`）**：照改法做了，规则记在 `docs/decisions.md` ADR-007 末尾「2026-12-16 补：在「文件」App 里改名、移动开着的文稿，文稿页不闪」，坑记在 `docs/pitfalls.md`「剪贴板、拖放与文件」。施工时定下、和上文写法不同或多出来的几处：
       - **记在会话上，旧地址由文稿交过来**：`DocumentSession.addressBeforeExternalMove`（被观察的属性）。系统在 `super.presentedItemDidMove(to:)` 里就把 `fileURL` 换成了新地址（反向核对改成在 super 之后读，用例都报错），所以 `MarkdownDocument` 在调 super 之前读出旧地址，和新地址一起交给会话（`onPresentedItemDidMove` 改成带两个地址）。会话在主线程上收到通知、交给上层迁移之前记下；没有上层来迁的（没有 `onDidMoveExternally`）、已经关掉的、已经和原件断开的不记，挪进废纸篓的照旧直接判成删除。迁完之前又搬了一次，留最早的那个：迁完之前逻辑路径一直是旧的，旧路径在索引里对着的是最早的地址。
       - **按旧路径怎么认**：会话池的 `existingSession(for:)` 原来要「会话打开的就是索引里这个路径对着的文件」，改成也认搬走之前的地址（`matchesFileOrAddressBeforeMove(at:)`）；重新扫描完、迁移之前索引里已经没有旧路径，`WindowModel.documentSession(for:)` 走「和原件断开了」的那一支，直接取回搬走中的会话。拷贝、共享前存盘的 `flushSaves(under:)` 仍按现在的文件认（文件已经不在旧地址，照旧报「位置已改变」，不拿旧地址去拷贝、共享）；新建会话的 `session(for:…)` 没改（搬走中的会话在前面那一支已经取回，走不到它）。
       - **什么时候清**：`SharedAppStore.handleExternalDocumentMove` 开头取下这个会话，结束时（迁到新路径、还在原路径、判成删除）清掉（`finishExternalMove()`，放在 `defer` 里）；`detach`、存好关掉、放弃改动关掉时也清。迁移本身的时机没改：仍是重新扫描完再迁会话、改标签页。
       - **没处理的一瞬**：系统在文件协调的队列上换了 `fileURL`、到主线程上会话收到通知之间，按旧路径还是取不到。这期间没有被观察的属性在变，界面不会为此重新读，不处理（要处理就得在文件协调的队列上加锁记地址）。
       - **这一小段里还有谁按路径找会话**（逐个看过）：文稿页、标签页总览的缩略图和摘要、截图、查找、离开和关页前的检查、补救框、第 2 件的「打开这篇文稿」都经 `existingSession(for:)` 或 `documentSession(for:)`，都取得到了；文件面板、标签页标题只按路径显示名字，不找会话，迁完之前显示旧名字（原来就这样）；文件操作的 `closeSessions(under:)` 按会话池的键找（迁完之前键是旧路径），没有改。
       - **用例**（`PreviewTabTests` 改写 1 条，新文件 `ExternalDocumentMoveTests` 4 条，共用新文件 `SessionLookupWatcher`：照文稿页的做法，读过的被观察属性一变就重新取一次会话、记下来）：
         - `PreviewTabTests.testExternalRenameAndMoveKeepPreviewReadingPosition`：改名、跨目录移动以后窗口里还是原来那个网页视图、页面没有重新加载（加载完做的记号还在），阅读位置不变，基地址换到新目录；收到通知到迁完之间，文稿页每次重新读都取得到这个会话；截图、按行滚动的闭包换了路径照样用得上（2B 的守卫按会话比，这一项在改之前也过）。
         - `testOldPathKeepsFindingTheSessionUntilItMigrates`：两个窗口都开着、有没存的字，改名再挪进子文件夹：两个窗口这一小段里都取得到，迁完都改到新路径、还是这个会话，会话池里旧路径不再指着它；字存进新地址，搬走之前的两个地址上没有冒出文件。
         - `testMovedOutOfTheWorkspacesEndsAsDeletedAndForgetsTheOldAddress`：挪出所有工作区：判定之前取得到；判成删除以后清掉地址，标签页留在原页（1B），字还在，旧地址上没有冒出文件。
         - `testStandaloneDocumentRenamedOrMovedInFilesKeepsItsSession`：原地打开的外部文稿改名（逻辑路径跟着改）、挪到别的文件夹名字不变（逻辑路径不变，等重新扫描完换上新地址）。
         - `testAddressBeforeTheMoveIsKeptOnlyUntilTheMoveIsHandled`（白盒）：记、留最早的、处理完清、断开清、两种关掉都清；没有移动回调的不记，断开了的不记，挪进废纸篓的不记。
         - `DocumentSessionTests.testExternalMoveToTrashMarksSessionDeletedRemotely` 跟着回调的新写法改了一处调用。
       - **在改之前的实现上**：前四条（用到新属性的地方补一个恒为 nil 的垫片，跑完删掉）全部失败，共 10 处：文稿页按旧路径取不到会话 8 处（预览那条改名、移动各 1，两个窗口各 2，挪出工作区 1，外部文稿改名 1），预览那条网页视图换了一个、页面重新加载过各 1 处（这一次只在跨目录移动时）。预览那条另连跑 5 次，每次改名、移动都换了网页视图、都取不到会话。外部文稿挪到别的文件夹、名字不变那一段在旧实现上不出错（逻辑路径不变，换上新地址之前文稿页没有要重新读的时候）。第五条没有在旧实现上跑。
       - **反向核对**：逐处改坏 12 处，各跑一遍这 5 条，每次跑完恢复（和改之前逐字节一样），每处都有用例报错：旧地址在 super 之后才读、会话池认会话时不看旧地址、`existingSession` 照旧只认现在的文件、窗口不取回搬走中的会话，这四处前四条都报错；收到通知不记，5 条都报错；不留最早的、断开了的也记、断开时不清、存好关掉时不清、放弃改动关掉时不清，这五处只有白盒那条报错；处理完不清，两个窗口那条和外部文稿那条报错（挪出工作区那条靠判成删除时清；预览那条不报：第二次移动时地址没有变，文稿页没有要重新读的时候）；清地址的方法什么都不做，4 条报错。
       - **读代码看到、没有改的**（**未验证**）：
         - 这一小段里在新路径上又打开它（重新扫描完以后文件列表里出现新路径）：会话池按新路径找不到它，另开一个会话（同一个文件两个 `UIDocument`）；迁移时 `migrateActiveSession` 直接放弃新开的那个，里面要是打了字会丢。原来就这样。（2026-12-17 作者定修，已改：3E-6 补，`8ad3543`，按新路径借出的就是正在搬的会话，见本小节末尾「作者看过以后定的」。）
         - 连着搬两次、第一次的重新扫描还没完：第一次的处理里第一个新地址已经不在，会话被判成在别处删除；第二次的处理再把它迁到最后的位置，横幅却说被删了。原来就这样。（2026-12-17 作者定修，已改：3E-6 补，`05b7e53`，前一次看到会话又搬过了就交给后一次，见本小节末尾「作者看过以后定的」；原地打开的外部文稿那一支没改。）
         - iCloud 状态恰好在这一小段里落定：`pruneStaleICloudTabs` 只跳过和原件断开的会话，搬走中的云端文稿的标签页照旧会被换成起始页。原来就这样。
         - 迁完之前点文稿里的相对链接，按旧路径的目录解析（文稿页和会话交出去的都还是旧路径），跨目录移动的话可能找不到；改之前这一小段里文稿页多半已经换成「找不到文稿」，碰不上。
       - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MDMdEModelTests` 221/221（新增 4 条，改写 1 条），`-test-iterations 3` 共 663 次全过。界面回归用例 `testRenameRightAfterCreateKeepsLatestText`、`testFilePanelContextShareAndPlusMenuCreatePrompt` 通过（跑之前重启了这台模拟器；日志里改名、两次「删除」都点到了，没有新的 `MDMdE-*.ips`）。Debug（含 UI 测试目标）、Release 模拟器构建各在全新的构建目录里从头构建，零警告（Debug 的日志里唯一一行带 warning 的是 `appintentsmetadataprocessor` 自己的提示），Release 包抽查通过。`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`）。文稿页不闪是在模型测试里托管文稿页量的（网页视图是不是同一个、页面有没有重新加载），界面上没有看过；没有界面文字改动，没有截图。真机、真的「文件」App、iCloud 文稿上未验证，要看的记在第六节。
  4. **收藏不再自动清理，找不到的显示成灰色**（作者 2026-12-16 定）。
     - **为什么**：3E-1 收拢的「还没落到本机的云端收藏」和初扫完成后再留 300 秒的宽限期，都是因为 App 会自动清掉找不到的收藏，清错了推上云端会抹掉别的设备上的收藏；宽限期这条路 App 侧测不到，只有包里的单元测试。收藏不再自动清理，这类错误从结构上就没有了。
     - **改法**：收藏只在用户的明确操作里去掉：取消收藏，在 App 里删掉（`broadcastDeletedPrefix`），关 iCloud 云盘、换账号时清本机列表里的云端收藏（这两处不往云端推，照旧）。在 App 里改名、移动照旧跟着改。`pruneStalePathsAfterICloudResolution` 不再清收藏（「最近项目」照旧清：它不同步，清了不影响别的设备）。云端来的收藏不管本机有没有那个文件，都换算成逻辑路径直接放进 `favorites`，推上云端时原样带上；`UnresolvedRemoteFavorites`、宽限期、`mergeFavoritesDetailed` 里 `preservesUnresolved` 那一路随之删掉。别处还有没有按「找不到」清收藏的，施工时逐个找。
     - **起始页**：找不到的收藏（不是文件、不是文件夹，也不是等重新授权的外部文件夹或单独打开的文稿）显示成灰色，点一下提示找不到（可能还没同步下来，也可能已经在别处删掉）；长按菜单里本来就有「从个人收藏中移除」。iCloud 还在连接时不算找不到（照旧提示「正在连接iCloud」），不先闪一下灰。iCloud 整个用不了（不是连接中）时，云端收藏也留着、灰着，点了提示 iCloud 用不了；现在这种时候是清掉（不推上云端）。找不到的时候分不清是文件还是文件夹，图标怎么画施工时定。
     - **要注意**：云端收藏存的是规范路径，换算到本机时现在会按本机已有的文件做大小写匹配（`resolveExistingLocalPath`）。文件还没到时没得匹配，只能按云端的写法换算；文件到了以后大小写对不上的话，这一条会一直灰着。施工时定是判断「找得到」时不区分大小写，还是文件到了以后重新换算一次。
     - **用例**：重写 3E-1 补的两条未落盘收藏用例（`SharedAppStoreCloudStateTests` 里名字带 `UnresolvedRemoteFavorites` 的两条）、同一个类里的 `testPruningStaleFavoritesAfterContainerResolvesDoesNotWriteToCloud`、`ICloudSyncTests.testPendingICloudLoadPrunesStalePathsWhenICloudUnavailable`（这两条现在钉的是清掉）和 `ICloudSyncStateTests.swift` 里的 `UnresolvedRemoteFavoritesTests`（宽限期 9 条），改成：找不到目标的收藏（本机的、iCloud 的）在 iCloud 状态落定、初扫完成、过了 300 秒以后都还在；别的设备来的、本机还没有的收藏留在列表里，下次推上云端时原样带上；在 App 里删掉、取消收藏照旧去掉并推上云端；关 iCloud 云盘、换账号照旧只清本机、不推。iCloud 用不了时云端收藏还在。`ICloudSyncTests` 里别的依赖自动清理的用例施工时逐条找出来改。
     - **结论（2026-12-16，已完成，`0b4ee7a`）**：照改法做了，规则记在 `docs/decisions.md` ADR-007 末尾「2026-12-16 补：收藏不再自动清理，找不到的显示成灰色」。施工时定下、和上文写法不同或多出来的几处：
       - **原来按「找不到」清收藏的地方**（逐个找过，四处，都去掉了）：启动时按文件索引过滤（`SharedAppStore.init`，只留迁移旧写法、去重）；iCloud 状态落定以后清（`pruneStalePathsAfterICloudResolution`，「最近项目」照旧清）；合并云端记录时本机找不到文件的不进列表、本机列表里有却找不到的去掉（`mergeFavoritesDetailed` 的 `preservesUnresolved` 那一路，换成只交回列表的 `ICloudFavoriteCodec.mergeFavorites`）；过了宽限期就不再带上推云端（`UnresolvedRemoteFavorites`，连同 9 条单元测试删了）。只用来清它的 `CloudPreferencesSync.onAccountDidChange` 回调没有用处了，一起删了。窗口的标签页、「最近关闭」、文件列表都不碰收藏。
       - **云端来的收藏怎么进列表、怎么推回去**：不管本机有没有文件都换算成逻辑路径放进 `favorites`。顶级文件夹这台设备上还没有时，原来换算不出来（返回 nil），现在按它同步下来以后的逻辑名 `iCloud:<文件夹名>` 换算；推回云端时不在映射表里的 `iCloud:` 路径去掉前缀换回规范路径（原来只认单段的）。这样推上去的记录和收到的一样，不靠另外记着。
       - **只在容器接好、文件索引也跟上以后并**（`mergeRemoteICloudFavorites` 多了两道守卫，上文没写）：iCloud 用不了、关着的时候不并，本机列表里的 iCloud 收藏不动（关 iCloud 云盘时清掉的不会被别的设备改了收藏、收到通知时并回来；原来这种时候并出来的都算「没落盘」，不进列表，效果一样），容器接好时（`handleICloudStateChange`）按最近一次读到的记录并；索引还没跟上时按索引找不到本机的写法，会把已经换成本机写法的那一条换回云端的写法、挪到最前面，所以等索引跟上。每次重新扫描完都并一次（原来只在有没落盘的、初扫完成以后才并）。
       - **大小写（施工时定）**：选了「文件到了以后重新换算一次」，不在判断「找得到」时不区分大小写。列表里的路径和磁盘上的写法一致，文件列表的星标、「添加到/从个人收藏中移除」、改名跟着改都是按路径精确比的，判断时不区分大小写的话，起始页这一条正常了，文件列表里那一行却不算收藏，再收藏一次就有两条只差大小写的（ADR-007「文件名大小写规则」：读与引用严格对齐磁盘真实大小写）。换算靠每次重新扫描完再并一次，换写法时这一条挪到最前面（原来就这样）。为此 `WorkspaceStore.existingPathMatchingCaseInsensitively` 改成只给大小写对得上的那几个比先后，不再每次把整个索引排一遍（结果不变）：找不到的收藏用户不移除就一直在，每次重新扫描完都要查一遍。
       - **iCloud 连接中不闪灰**：上文写「iCloud 还在连接时不算找不到」。施工时量到还有一小段：`updateICloudState` 先把状态换成可用、再等扫描把索引套上，这一小段里容器里的文件在索引里都查不到，冷启动时 iCloud 收藏会先闪一下灰（反向核对量到）。所以快照带上它扫的是哪个容器（`ScanSnapshot.iCloudDocumentsDirectoryURL`），套上时记在 `WorkspaceStore.indexedICloudDocumentsURL`，和现在的地址对不上就是索引还没跟上（`isAwaitingICloudIndex`），这时照「连接中」显示。连接中的 iCloud 收藏一律算连接中，索引里还留着上一回的也一样（原来的起始页就是这样）。
       - **起始页**：判断下沉到 `MarkdownCore.FavoriteStatus`（找得到或等重新授权 / iCloud 连接中 / iCloud 用不了 / 找不到，后两样灰），`WindowModel.favoriteStatus(of:)` 取索引和 iCloud 的状态，点一下由 `WindowModel.openFavorite(_:usesSidebar:)` 处理（原来写在视图里）。灰色用 `Color.secondary`（名称、图标、星标），所在文件夹那一行本来就是次要颜色。灰着的长按菜单不给「在新标签页中打开」（点了什么都不会发生），只有「从个人收藏中移除」。旁白读出「找不到」「iCloud用不了」。iCloud 用不了含关着的（关 iCloud 云盘时本来就清掉了，正常碰不上）。
       - **图标（施工时定）**：找不到的画虚线框里的问号（`questionmark.square.dashed`），不按扩展名去猜是文稿还是文件夹（文件夹名可以带点，文稿可以没有扩展名，猜错了反而误导；名字本身看得出是不是文稿）；iCloud 用不了的画带斜杠的云（`icloud.slash`），原因一眼看得出来。（2026-12-17 作者改：灰着的不另画图标，和找得到的一样按是不是文件夹画，见本小节末尾「作者看过以后定的」里「新加的提示按 Apple 口吻改写」那一条。）
       - **和上文写法不同的**：点了的提示分两句：iCloud 里的说「可能还没从iCloud同步下来，也可能已在别处删除」，本地工作区、外部文件夹里的不会「还没同步下来」，说「可能已在别处删除或移走」。
       - **收藏还在哪里显示**（上文让找）：只有起始页成列显示。文件列表（iPad 边栏、文件面板）只在找得到的那一行上画星标，找不到的本来就不在列表里；地址栏、底栏菜单里的「添加到个人收藏 / 从个人收藏中移除」是对当前文稿的。这几处不用改。
       - **用词**（草稿，截图和用词待作者定）：轻提示「找不到“X”，可能还没从iCloud同步下来，也可能已在别处删除。」「找不到“X”，可能已在别处删除或移走。」「iCloud用不了，打不开“X”。」，连接中的照旧「正在连接iCloud，请稍候…」。（2026-12-17 作者定稿，三句都换了，旁白里的「iCloud用不了」换成「iCloud不可用」，见本小节末尾「作者看过以后定的」里「新加的提示按 Apple 口吻改写」那一条。）
       - **用例**：
         - 先钉住原来的表现（新文件 `App/Tests/FavoriteKeepingTests.swift` 6 条，改之前的实现上 6 条全过）：本机的收藏找不到了，重新扫描不清、iCloud 一落定就清、启动时找不到的直接丢；iCloud 用不了时 iCloud 收藏清掉、恢复以后不回来；云端记录里有、本机文件没了的，重开 App 时丢掉、推云端照样带上；云端记录和文件大小写不一样，文件到之前不在列表里；取消收藏、改名、删除推上云端；关 iCloud 云盘只清本机、不推，关着时云端记录变了不并进来。
         - 改完按新规矩改写成 8 条：本机的找不到了，重新扫描、iCloud 落定、重开 App 都在，灰着，点了提示找不到、不开标签页，找得到的文件夹在文件列表里显示、文稿打开，长按移除才去掉；iCloud 连接中照常显示、点了提示连接中，用不了时留着、灰着、提示用不了，恢复以后找得到的正常、找不到的提示找不到；冷启动连接 iCloud 时像起始页那样盯着状态，连容器接好、索引还没跟上的那一小段也读到，一次都没灰；云端记录里有、本机文件没了的留着、灰着、推云端照样带上，用户移除才去掉并推上去；大小写不一样的文件到之前灰着、到了以后换成本机写法、不写云端；索引跟上之前收到云端记录不并（通知恰好在那一小段里到）；取消收藏、改名、删除照旧；关 iCloud 云盘照旧，再打开时云端记录里没有文件的也进列表、灰着。
         - `SharedAppStoreCloudStateTests` 改写 4 条：名字带 `UnresolvedRemoteFavorites` 的两条改成 `testRemoteFavoriteWithoutLocalFileIsListedAndCountsAsLocal`（没落盘的那一条进列表，晚到的首次同步通知重新比对时两边一样）、`testTurningSyncOffKeepsRemoteFavoritesWithoutLocalFiles`（关同步以后它还在本机列表里，云端随后去掉了它，再打开同步时问以哪边为准，选以云端为准跟着去掉、不写云端；原来关同步时就忘了它、不问）；`testMergingArrivedRemoteFavoriteDoesNotWriteBackToCloud` 改成 `testMergingRemoteFavoritesDoesNotWriteBackToCloud`（文件到了已经不会改列表，改成云端记录变了的时候并进来、不写回去）；`testPruningStaleFavoritesAfterContainerResolvesDoesNotWriteToCloud` 改成 `testMissingFavoritesStayAfterContainerResolvesAndNothingIsWritten`（云端记录里也还有那一条，原来的写法里云端记录本来就没有它，新规矩下按云端记录去掉，测不出差别）。
         - `ICloudSyncTests`：`testPendingICloudLoadPrunesStalePathsWhenICloudUnavailable` 改成 `testPendingICloudLoadKeepsFavoritesButPrunesRecentWhenICloudUnavailable`；逐条找过依赖自动清理的，另有 `testNewDeviceDoesNotOverwriteCloudPreferencesOrWipeUnsyncedRemoteFavorites` 一条（断言没落盘的不在列表里），改成在列表里、文件到了以后先后不变。别的收藏用例（跨设备同步、首次同步的三种选择、换号、升级）都是文件在的，不受影响。
         - 包里：删掉 `UnresolvedRemoteFavoritesTests` 9 条；`ICloudSyncStateTests.swift` 新增 `ICloudFavoriteKeepingTests` 6 条（没文件的进列表、并多少次都在、换算回去和云端记录一样、云端记录里没有了的去掉、大小写跟着本机文件、顶级文件夹不在映射表里的换算）和 `FavoriteStatusTests` 4 条；`ICloudRulesTests` 里 `testFavoriteMergePreservesUnresolvedRemoteEntriesUntilFilesArrive` 改写成 `testFavoriteMergeListsRemoteEntriesBeforeTheirFilesArrive`，另两条跟着新接口改了调用的写法。「初扫完成、过了 300 秒以后都还在」：App 侧的测试里没有元数据查询，初扫完成走不到；合并和推送里已经没有时间、初扫完成与否这样的输入，包里那条「并多少次都在」钉的是这个。
       - **在改之前的实现上**：改写后的用例放回改之前的实现（草稿目录里的拷贝，给新接口补了旧样子的垫片：起始页没有灰的、点一下照原来的视图），App 侧 12 条失败（38 处）：`FavoriteKeepingTests` 7 条里 6 条（取消收藏、改名、删除那条原来就这样，通过；「索引跟上之前不并」那条是后加的，旧实现上没有这个判断，没有跑）、`ICloudSyncTests` 2 条、`SharedAppStoreCloudStateTests` 4 条，都是找不到的收藏被清掉或不进列表、没有灰、没有提示；包里 9 条失败（16 处）：`ICloudFavoriteKeepingTests` 6 条全部、改写的那条，`FavoriteStatusTests` 2 条（旧实现没有这个判断，垫片只给连接中和正常两种）。
       - **反向核对**：逐处改坏 25 处，各跑对应的用例（App 一侧跑 `FavoriteKeepingTests`、`SharedAppStoreCloudStateTests`、`ICloudSyncTests` 共 45 条，包里跑相关的 55 条），每次跑完恢复（和改之前逐字节一样），每处都有用例报错。App 15 处：启动时照旧按找不到过滤、落定后照旧清、关着时也并、索引没跟上也并、重新扫描完不并、并时不按本机写法找、起始页不看索引跟上没有（量到闪灰：容器可用、两条都是找不到）、套快照时不记容器地址（14 条报错）、点 iCloud 用不了的照旧打开、找不到的 iCloud 收藏说成本机那一句、点文件夹不在文件列表里显示、关 iCloud 云盘和换号时不清、删掉不去掉、推云端只带找得到的、给比对的快照只算找得到的；包里 10 处：合并跳过找不到的、规范路径只认单段、换算不出没有顶级文件夹的、云端没有了也留着、不换本机写法、连接中也合并、索引里有就先于连接中、用不了说成找不到、用不了的不灰、等重新授权的算找不到。界面上的颜色、图标、长按菜单模型测试测不到，没有改坏。
       - **读代码看到、没有改的**（**未验证**）：
         - iCloud 用不了时在这台设备上移除一条 iCloud 收藏，推不上去（容器不可用时不推，照旧），同步开着的话 iCloud 恢复以后按云端记录又回来，要再移除一次。原来这种时候 iCloud 收藏已经被清掉、移除不了，这条路是这一件新出来的；要改得让容器不可用时也能推（映射表是空的，靠去前缀换算），涉及什么时候能推，没有动，待作者定。（2026-12-17 作者定修，已改：3E-6 补，`514aeb3`，这时也推上云端，只把这一次的改动套到云端此刻的记录上，见本小节末尾「作者看过以后定的」。）
         - 推回云端时不在映射表里的 `iCloud:` 路径直接去前缀：顶级文件夹在本机的名字带序号（容器里两个文件夹只差大小写或规范化，iCloud 的冲突层多半不让出现）而那一刻映射表里还没有它时会换算错。理论上的情形，没有处理。
         - 「最近项目」的点按照旧只看「连接中」（`isPossiblyPendingICloudPath`），容器刚接好、索引没跟上的那一小段里点云端的那一条什么都不发生；iCloud 文件夹收藏在连接中时图标是文稿（索引里还没有它，不知道是文件夹），连接好以后变回文件夹。原来就这样。
       - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MarkdownCore` 300/300；`MDMdEModelTests` 229/229，`-test-iterations 3` 共 687 次全过（加最后一条「索引跟上之前不并」之前另跑过一次 228 条的 3 轮，684 次全过），`FavoriteKeepingTests` 另连跑 5 轮 40/40。界面回归用例 `testRenameRightAfterCreateKeepsLatestText`、`testFilePanelContextShareAndPlusMenuCreatePrompt` 通过（跑之前重启了这台模拟器；日志里改名、两次「删除」都点到了，没有新的 `MDMdE-*.ips`）。Debug（含 UI 测试目标）、Release 模拟器构建各在全新的构建目录里从头构建，零警告，Release 包抽查通过。`verify.mjs`、语言服务的测试没有重跑（没改 `src/`）。起始页的灰色、图标、轻提示在界面上没有看过（截图和用词待作者定）；真机、双设备未验证，要看的记在第六节。
  5. **「斟酌笔记」改成打开开关时问一次**（作者 2026-12-16 定：照 1C 打开同步时弹框问的做法，是作者提的；按钮直接写动作、不盖掉云端，也是作者定的）。
     - **为什么**：现在是在猜这台设备是不是第一台（等元数据初扫完、看容器空不空、记「建过」标记），猜的这几条路在模拟器上走不到。用户自己知道答案，问一句就不用猜；弹框的做法和 1C 一样，按钮的字不一样（见下面「问法」）。顺带解决两件现在解决不了的：在别的设备上删掉过「斟酌笔记」，这台设备打开开关时现在会补建回来；3E-1 作者定了不改的那条（初扫完成前容器重连，补建跟着作废）随之不存在。
     - **改法**：App 不再自己建「斟酌笔记」。用户在设置里打开「使用iCloud云盘」、容器接好以后，容器里没有「斟酌笔记」就问一次，已经有就不问；`ICloudSyncService` 探测到容器里本来就有东西、自动打开的也不问。提示框照 1C 的做法（`PreferencesSyncPrompt` 那一套，窗口和设置页都挂着），设置页开着也弹得出来。没有「斟酌笔记」时新文稿落在 iCloud 根目录（`FileTreeCreateRules.toolbarDestination` 本来就这样回落，已核对）。提示框开着就退出 App，下次不再问；关掉开关再打开会重新问。三个选项：
       - 「等云端同步过来」：开关开着，不建文件夹，别的设备上的文稿等它同步过来。
       - 「新建“斟酌笔记”」：没有同名的就建（`ensureICloudDefaultWorkspaceSeeded` 里本来就查同名），然后展开 iCloud 那一节。只是新建一个空文件夹，不动云端已有的东西。
       - 「取消」：开关退回关闭，同 1C（走关闭「使用iCloud云盘」的那一套）。
     - **问法**：按钮直接写动作，不用 1C 的「以云端为准 / 以本机为准」（作者 2026-12-16 定）：字面上就是会发生的事，不容易选错；1C 的「以本机为准」是拿本机盖掉云端，用在这里名不副实。标题和说明是草稿，施工时截图给作者定：标题「iCloud云盘里还没有“斟酌笔记”」；说明「在别的设备上用过斟酌的话，等那边的文稿同步过来就行；第一次用就新建一个。」；按钮「等云端同步过来」「新建“斟酌笔记”」「取消」。
     - **不盖掉云端**（作者 2026-12-16 定）：作者问过要不要照 1C 改成盖掉，定了不盖：盖的是文稿，得删掉云端「斟酌笔记」里的东西，删除会同步到所有设备；问的那一刻这台设备多半还看不到云端有什么（正因为看不到才问），等于闭着眼盖；本机这一边也没有东西拿去盖（本地工作区按设计不往 iCloud 搬）；选错的代价也不对等，不盖的话选错了只是多一个「斟酌笔记 2」。想把本地文稿搬上 iCloud 是另一个功能，文件列表里移动、拷贝就能做。
     - **删掉的**：`MarkdownCore.ICloudSeedSchedule` 和 `ICloudSyncStateTests.swift` 里的 `ICloudSeedScheduleTests`（9 条）；`SharedAppStore.seedICloudDefaultIfPendingAfterGather()` 和初扫完成时调它的那一处；每次容器接好时按「从没建过、容器又是空的」自动补建的那一路；「建过」标记（`WorkspaceStore` 的 `iCloudSeededKey`、`resetICloudSeededFlag()`）；`ensureICloudDefaultWorkspaceSeeded` 的 `forceIfMissing` 参数。只留一个「用户刚打开开关、还没问」的标记，下一次容器接好时用掉；容器一时接不上就留着（同现在）。
     - **代价**：选错了才有后果。第二台设备上选「新建“斟酌笔记”」，那边同步过来以后会有「斟酌笔记 2」；第一台设备上选「等云端同步过来」，就没有这个文件夹，自己建一个就行。
     - **用例**：重写 `SharedAppStoreCloudStateTests` 里补建的 4 条和 `ICloudSyncTests.testICloudAutoSeedDisableEvictAndDefaultCreateLocation`（第 1、5 步现在钉的是自动建、删掉以后重开开关自动补建），改成：打开开关、容器接好后有提示，选「新建“斟酌笔记”」建、选「等云端同步过来」不建且开关开着、选「取消」开关退回关闭且不建；容器里已有「斟酌笔记」不提示；自动打开的容器既不提示也不建；删掉「斟酌笔记」以后回前台、重开 App 都不会自己回来；关掉开关再打开会再问；正在关闭云盘时拨开关不留下请求（原有）。和 1C 的提示框一样，模拟器没登录 Apple 账号时开关用不了，提示框在模拟器界面上看不到，只能真机看（施工时再确认一次）。
     - **结论（2026-12-17，已完成，`5e3d3a3`）**：照改法做了，规则记在 `docs/decisions.md` ADR-007 末尾「2026-12-17 补：「斟酌笔记」改成打开开关时问一次」。上文「删掉的」都删了，`MarkdownCore` 291/291（删 9 条）。施工时定下、和上文写法不同或多出来的几处：
       - **标记和问的时机**：要问的标记 `SharedAppStore.asksAboutDefaultFolderOnNextConnection`（只在内存里）由 `enableICloudDrive()` 置上（正在关闭云盘时不置，原有），`handleICloudStateChange` 在容器接好（`.available`）时用掉，套上容器以后在后台看容器的 `Documents/` 里有没有叫「斟酌笔记」的项目，没有才问（`isAskingAboutICloudDefaultFolder`）。「有没有」和新建时的判重一样（`WorkspaceStore.hasICloudDefaultWorkspaceEntry(in:)`：不区分大小写，算上没下载的 `.icloud` 占位符），所以问了点「新建」一定建得出来；不用文件索引（`hasICloudDefaultWorkspace` 只认一模一样的名字）。看磁盘那一会儿开始关云盘了也不问。问不问排在清「最近项目」等收尾之前（用例靠「最近项目」里一条不存在的被清掉，判断这一轮做完了）。
       - **关掉开关时丢掉**（上文没写）：关 iCloud 云盘成功时，还没问的标记和正在问的提示框一起清掉；关掉再开会再问靠的是重新置标记。原来用户打开开关的请求关掉开关时不丢（`ICloudSeedSchedule` 只作废等初扫的那一次），之后容器不经过开关接上会补建，改写后的用例在旧实现上量到了。换 Apple 账号时标记、提示框都不动：标记还没用掉的，新账号的容器接好时问；提示框开着时换了账号，点「新建」按那一刻的容器建（`createICloudDefaultFolder` 现取容器地址，接不上就什么都不做）。原来换账号时清「建过」标记，现在没有这个标记。
       - **提示框的挂法**：`ICloudDefaultFolderPromptAlert`（`SheetsView.swift`，紧挨着 1C 的 `PreferencesSyncPromptAlert`）。主界面的弹窗槽加了 `.iCloudDefaultFolder`（排在 `.preferencesSync` 之后），设置页上也挂一份；设置页上 1C 的提示和设置页自己的三个提示框（「关闭iCloud云盘？」「无法关闭iCloud云盘」「无法在“文件”中显示」）开着时先等它们收起，不同时弹两个（同时为真时后一个会被系统丢掉，`WindowModals` 单槽的理由）。算进 `hasSheetPinnedModal`（窄屏常驻面板钉住，`docs/pitfalls.md`「sheet 与常驻文件面板」）。只由三个按钮回答，绑定的写入什么都不做；`answerICloudDefaultFolderQuestion` 先同步清掉 `isAskingAboutICloudDefaultFolder`，新建、关闭接着在后台做，返回那一步的 `Task`（没有要等的返回 nil），按钮的动作返回时提示已经清掉，系统收起弹框以后不会读到旧值再弹一次。
       - **新建**：排在容器状态处理的同一条队（`iCloudStateTask`）上，关 iCloud 云盘也等它建完；建完重新扫描，展开 iCloud 那一节和「斟酌笔记」（原来初扫完成后补建的那一段照搬）。建不成不提示，同原来。
       - **取消**：调 `disableICloudDrive()`，不再弹「关闭iCloud云盘？」的确认框（用户刚打开、选的就是取消）。关不掉（被打开着的文稿挡下）时错误交回界面：主界面用 `showFileOperationError`，设置页用设置页自己的「无法关闭iCloud云盘」（第 2 件的那一个，带「打开这篇文稿」），标题都是「无法关闭iCloud云盘」。
       - **新文稿的落点**：没有「斟酌笔记」时 `FileTreeCreateRules.toolbarDestination` 回落到 iCloud 根目录（`.iCloudDocumentsRoot`），核对过（包里原有断言），改写的 `ICloudSyncTests` 第 5 步也断言了，新文稿是 `iCloud:<名字>.md`。
       - **`ICloudSyncService` 没动代码**：初扫完成的回调 `onInitialGatheringFinished` 没有人接了，`hasFinishedInitialGathering`、`monitorsMetadataQuery` 也没有人读，只改了两处注释。元数据查询在模型测试里不启动，删这几段改的是测不到的后台投递，见下面「读代码看到、没有改的」。旧的「建过」标记 `mdmde_didSeedICloudDefaultWorkspace_v1` 留在已装设备的偏好里，没人读，没有清。
       - **用词**（照上文草稿，截图和用词待作者定）：标题「iCloud云盘里还没有“斟酌笔记”」，说明「在别的设备上用过斟酌的话，等那边的文稿同步过来就行；第一次用就新建一个。」，按钮「等云端同步过来」「新建“斟酌笔记”」「取消」（取消是 `.cancel` 角色）。施工时再确认过一次：模拟器没登录 Apple 账号，「使用iCloud云盘」开关是灰的（新建的 iPhone 13 mini 模拟器上用一条临时界面用例看过：iCloud 那一节状态「未开启」，「使用iCloud云盘」开关读出来不可用，说明是「请在系统“设置”中登录Apple账号…」；用例跑完删了），提示框在界面上走不到，没有截图。（2026-12-17 标题、说明和第一个按钮按 Apple 系统 App 的口吻改写了，「等云端同步过来」改叫「等待同步」，见本小节末尾「作者看过以后定的」里「新加的提示按 Apple 口吻改写」那一条。）
       - **用例**：
         - 先钉住原来的表现：`SharedAppStoreCloudStateTests` 新补 3 条（容器里已有「斟酌笔记」不重复建、里面不动；以前就开着、容器空的自动建一次，删掉以后回前台和重开 App 不再建；打开开关建了以后删掉，回前台和重开 App 不回来），加上原有的补建 4 条和 `ICloudSyncTests.testICloudAutoSeedDisableEvictAndDefaultCreateLocation`，共 8 条钉补建，改之前的实现上全过（连同同一个类里收藏的 5 条连跑 5 轮 65/65，iPhone 13 mini）。改完放上去：8 条里 5 条失败（原来自动建的几处），3 条照旧通过（自动接上的不建、已有的不重复建、关闭途中拨开关不留请求）；另有 `ICloudSyncTests.testDisableICloudDriveBlockedByCleanConflict` 和 `WindowPendingRequestTests` 的 iCloud 环境（`makeICloudApp`）靠打开开关时自动建「斟酌笔记」，改成容器里先放好「斟酌笔记」（打开开关时不问），用例本身测的东西没变。
         - 改写成 `SharedAppStoreCloudStateTests` 14 条（「斟酌笔记」那一节，原来 4 条）：打开开关问一次、选新建才建（空文件夹，原有东西不动，展开 iCloud 那一节和这个文件夹，回前台不再问）；选「等云端同步过来」不建、开关开着，那边的「斟酌笔记」同步过来以后不问、不多出一个；选「取消」开关退回关闭、回收本机副本、不建；「取消」关不掉时交回错误（挡住它的那一篇）、开关还开着；容器里已有不问；自动接上的、以前就开着的都不问不建（回前台、重开 App 也一样）；建了以后删掉，回前台、重开 App 都不回来、不问；提示框开着就退出 App，下次不问；提示框开着时关云盘，提示收起，再打开再问；容器一时接不上时先不问、接上了再问；正在关闭时拨开关不留标记（原有，走的是关成了的那一路），关闭没关成也一样（新加：关成了会清标记，没关成不清，只靠开关上的守卫）；打开开关时容器接不上、随后关掉，标记跟着丢掉。`ICloudSyncTests` 那一条改写、改名 `testICloudDriveAsksForDefaultFolderDisableEvictAndDefaultCreateLocation`：第 1 步问、选新建才建，第 5 步删掉以后重开开关再问、选「等云端同步过来」不建、新文稿落在 iCloud 根目录。包里删 `ICloudSeedScheduleTests` 9 条。
       - **在改之前的实现上**：改写后的用例放回改之前的实现（草稿目录里 `21c25fb` 的拷贝，给新接口补了旧样子的垫片：从来不问，「取消」等于在设置里关掉开关，另外两种什么都不做），App 侧 10 条失败（30 处）：`SharedAppStoreCloudStateTests` 9 条（22 处：没有提示、问之前就建了、以前就开着的空容器自动建、关掉开关以后用户的请求还在，容器不经过开关接上时补建）、`ICloudSyncTests` 1 条（8 处：第 1 步没问就建，第 5 步不再问、自动补建、新文稿落进补建的「斟酌笔记」）。同一个类里另外 10 条在旧实现上通过：表现没变的 5 条（已有不重复建、自动接上不建、建了删掉不回来、关闭途中拨开关两条）和收藏的 5 条；`WindowPendingRequestTests` 7 条、`testDisableICloudDriveBlockedByCleanConflict` 换了环境，新旧实现上都过。
       - **反向核对**：逐处改坏 15 处，各跑一遍 `SharedAppStoreCloudStateTests`、`ICloudSyncTests`、`WindowPendingRequestTests`（54 条），每次跑完恢复（和改之前逐字节一样），15 处都有用例报错：打开开关时不记下要问（9 条报错）；容器接好时不用掉标记（1 条：建了又删掉以后回前台又问）；容器里已有也问（1 条）；不看标记、容器每次接好都问（7 条：自动接上的、以前就开着的、关闭途中拨开关的也问）；容器接好时照旧自己建（14 条，原来补建的那一路放回去）；关云盘时不收起正在问的提示框（1 条）；关云盘时不丢还没问的标记（1 条）；选新建不建（4 条）；选新建以后不展开（1 条）；选取消不关开关（2 条）；取消关不掉时不交回错误（1 条）；选等云端也建（3 条）；回答以后不收起提示框（5 条）；正在关闭时拨开关照样记下（2 条：原有那条和新加的关闭没关成那条都报）；看有没有「斟酌笔记」恒为没有（1 条）。界面上的提示框（主界面的槽、设置页上的挂法、按钮）模型测试测不到，没有改坏；问之前的两道守卫（看磁盘那一会儿开始关云盘就不问、容器地址对不上不问）和关云盘时清提示框重叠（关成了会清掉），没有单独改坏。
       - **读代码看到、没有改的**（**未验证**）：
         - `ICloudSyncService` 里初扫完成的回调、`hasFinishedInitialGathering`、`monitorsMetadataQuery`、锁存初扫完成的 `pendingInitialGatheringFinished` 没有人用了（原来只为等初扫完成再补建）。元数据查询在模型测试里不启动、模拟器上也没有，删的话改的是测不到的后台投递，没有删，待作者定。
         - 设置页上 1C 的偏好同步提示框不等设置页自己的提示框（「关闭iCloud云盘？」等）收起：同时为真时多半被系统丢掉。这一件新加的提示框等了，1C 那个没有改（原来就这样）。
         - iPad 开着两个窗口时，两个窗口的主界面各自弹这个提示框（和 1C 的提示框一样，状态是共用的），在一个窗口里回答以后另一个跟着收起，界面上没看过。
       - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MarkdownCore` 291/291；`MDMdEModelTests` 239/239（新增 10 条，改写 5 条），`-test-iterations 3` 共 717 次全过。界面回归用例 `testSettingsPreservesNavigationAcrossRotation`（设置页挂了新提示框）、`testFilePanelContextShareAndPlusMenuCreatePrompt`（主界面弹窗槽）通过（跑之前重启了这台模拟器；日志里「设置」「法律信息」、新建文稿的「取消」都点到了，没有新的 `MDMdE-*.ips`）。Debug（含 UI 测试目标）、Release 模拟器构建各在全新的构建目录里从头构建，零警告（Debug 的日志里唯一一行带 warning 的是 `appintentsmetadataprocessor` 自己的提示），Release 包抽查通过。`verify.mjs`、语言服务的测试没有重跑（没改 `src/`）。提示框在界面上没有看过（截图和用词待作者定）；真机、双设备未验证，要看的记在第六节。
  6. **做不出书签的外部文件夹不挂**（3E-4 施工时记下；作者 2026-12-16 定：做不出书签就不挂）。
     - **现状（已核对，`62b5f85`）**：用「打开文件夹…」挂外部文件夹时，`ExternalFolderMounts.mount` 先给选的地址做书签（`SecurityScopeSystem.live.makeBookmark`，先试默认选项、再试 `.minimalBookmark`），存进偏好，下次启动靠它找回这个文件夹。两样都做不出时走 `mountWithoutBookmark`：文件夹读得了就只在这次运行里挂着，不存书签。之后整张表一重新解析（`reload()`：挂载、重新授权、卸载别的外部文件夹都会调），它就从列表里掉了，没有提示；里面开着的文稿也不经过移除时「先存好、关掉，再放掉权限」那一步（`WindowModel.removeWorkspace` 走 `withClosedDocuments`），这些标签页之后怎样没有核对。重开 App 也没有它，不留「等重新授权」那一行。替等重新授权的那一行选了新地址、又做不出书签时，这次运行里能用、排到最后，下次启动又等重新授权。真机上什么时候会做不出书签没有查过；按系统的做法，记住用户选过的文件夹靠的就是书签，多半很少碰到。
     - **改法**：做不出书签就不挂：挂载表不变，抛错，提示框说清是斟酌记不住这个位置（现在挂载失败的提示框标题是「无法打开文件夹」，说明用的是错误自带的文字；说明的用词施工时截图给作者定）。重新授权时做不出书签也一样：报错，那一行仍然等重新授权。`mountWithoutBookmark` 连同它的三个分支删掉，挂上的外部文件夹一定有存下来的书签，重开 App 要么能用、要么留一行等重新授权。「刚做的书签解析不回来、而选的地址读得了，这次运行直接用它」那一条不动：书签存下了，下次启动这一行等重新授权，看得见。
     - **代价**：真有哪个文件提供器做不出书签的话，它的文件夹就挂不上了（原来这次运行里能用）。单篇文稿还能用「打开文件…」原地打开，那条路做不出书签也照样打开（`WorkspaceStore+ExternalFiles.swift` 登记时书签是可选的，已核对）。第六节 3E-4 那一项里「退出 App 再打开，外部文件夹还在」要是在哪个位置上不成立（多半就是那里做不出书签），施工前先报给作者再定。**施工前问过作者（2026-12-16）**：真机上挂过的文件夹（别的 App 的文件夹，例如 DJI Mimo；整个「我的iPhone」）从多任务里划掉再打开都还在，没有碰到做不出书签的位置，照改法做。网盘、外接存储、服务器作者没提，仍算未验证。作者同时看到的两处挂载问题（名字成了「Documents」、整个「我的iPhone」里 App 的文件夹不显示）和这一件无关，记在阶段 5「已知观察项」。
     - **用例**：`ExternalFolderMountTests` 里钉着做不出书签的三条（`testFolderWithoutABookmarkIsMountedForThisRunOnly`、`testMountingWithoutABookmarkOntoWorkspacesAlreadyInTheTable`、`testFolderMountedWithoutABookmarkIsDroppedWhenTheTableReloads`）改成：做不出书签时新挂、重复挂同一个目录、重新授权都抛错（文件夹读不了的照旧报原来那个错），挂载表、偏好里的书签、工作区列表都不变，账本里不多占、没有对不上账的；重新授权的那一行仍然等重新授权。3E-4 反向核对里「做不出书签的挂载 6 处」随之作废，改完按新写法另做。
     - **结论（2026-12-17，已完成，`31b3608`）**：照改法做了，规则记在 `docs/decisions.md` ADR-007 末尾「2026-12-17 补：做不出书签的外部文件夹不挂」。施工时定下、和上文写法不同或多出来的几处：
       - **怎么改的**：`ExternalFolderMounts.mount` 做不出书签时，在改表之前抛错：先看文件夹读不读得了（顺序同原来的 `mountWithoutBookmark`），读不了照旧抛 `CocoaError(.fileReadNoPermission)`，读得了抛新的 `ExternalFolderNotRememberableError`（`WorkspaceStoreTypes.swift`，带文件夹的显示名，和挂上以后列表里的名字同一个来源）。挂载表的三份记录、偏好都不动。`mountWithoutBookmark` 连同三个分支删了。`WorkspaceStore.mountExternalFolder` 只加了一句注释：`mount` 抛错就不重新扫描，列表、文件索引不动，开头那一次访问随函数返回结束。窗口一侧没改：`WindowModel.mountFolder` 原来就把挂载的错误弹成「无法打开文件夹」，说明用错误自带的文字。
       - **入口**（上文写「用「打开文件夹…」挂」）：挂外部文件夹只有 `WindowModel.mountFolder` 一条路，逐个找过调它的地方：「打开文件夹…」（起始页的卡片、文件面板「＋」、底栏「更多」、⌘O）、文件夹行上的「重新选择…」、把文件夹拖进文件面板、在「文件」App 里用斟酌打开文件夹，都一起改了。拖放里 `loadObject(ofClass: URL.self)` 那一路拿到的地址做不做得出书签没有查过（见下面「读代码看到、没有改的」）。
       - **重复挂同一个目录也报错**（照上文「用例」写的）：这个目录已经挂着、能用，存下来的还是原来那份书签，这一次只是续不上新书签；报错、什么都不改。原来同样还是这一个工作区，差别只在报不报错。界面上是「再选一次已经在列表里的文件夹，弹无法打开文件夹」，要同一个位置原来做得出书签、现在做不出才碰得到。
       - **说明的用词**（上文写施工时定）：「斟酌无法记住“<文件夹名>”的位置。」，按作者 2026-12-17 新定的口吻（Apple 系统 App 的口吻，句子短，用「无法」）。新挂、重复挂、重新授权用同一句：「没有添加」一类的说法放在重复挂、重新授权时不对。只说原因、没写建议：想过加「可以用“打开文件…”打开其中的文稿」，但那条路做不出书签时也只在这次运行里打得开（登记时书签是可选的），下次启动这一篇要重新授权，写进提示像是给了一个长久的办法，没加。标题照旧「无法打开文件夹」，按钮「好」。截图和用词待作者定。
       - **用例**：
         - 先钉住原来的表现：`ExternalFolderMountTests` 里钉着做不出书签的三条（`testFolderWithoutABookmarkIsMountedForThisRunOnly`、`testMountingWithoutABookmarkOntoWorkspacesAlreadyInTheTable`、`testFolderMountedWithoutABookmarkIsDroppedWhenTheTableReloads`）补了偏好里书签的断言（新挂的不存；重复挂、替等重新授权的那一行换地址时存下来的不动；并成一行时取下那一行的书签），另补一条从窗口挂的（`testWindowMountsAFolderWithoutABookmarkWithoutAnAlert`：新挂和「重新选择…」都照样挂上、文件面板展开过去、不提示）。这个文件 16 条在改之前的实现上全过，连跑 5 轮 80/80（iPhone 13 mini）。改完放上去：这 4 条失败（3 条在第一次做不出书签的挂载就收到新的错误，窗口那一条等不到文件夹出现），另外 12 条照旧通过。
         - 改写成「做不出书签就不挂」一节 4 条：`testFolderWithoutABookmarkIsNotMounted`（新挂两次都报记不住、带文件夹名，列表、文件索引、偏好里的书签都不变，不多占；读不了的照旧报读不了；重开 App 也没有；后来做得出书签了照常挂上、重开还在）、`testMountingAMountedFolderAgainWithoutABookmarkChangesNothing`（已经挂着的再挂、替它自己重新选：报错，列表、偏好里的书签不变，占着的仍是一次，重开 App 解析的还是第一次做的那份书签）、`testReauthorizingWithoutABookmarkKeepsTheRowWaiting`（替等重新授权的那一行选新目录、选中已经挂着的目录：报错，那一行仍然等重新授权、没有地址，不报改名，偏好里的书签不变，选的文件夹不占；重开 App 照旧；后来做得出书签了照常重新授权、ID 不变）、`testWindowSaysTheFolderLocationCannotBeRemembered`（从窗口新挂、「重新选择…」：弹「无法打开文件夹」，说明带文件夹名和「无法记住」，没有「打开这篇文稿」，文件面板不展开、不滚过去，等重新授权的那一行照旧）。每条都核对账本：不多占、没有对不上账的。
       - **在改之前的实现上**：改写后的 4 条放回改之前的实现（草稿目录里 `01cef3b` 的拷贝，补了错误类型的垫片，旧实现从来不抛它）全部失败（16 处）：新挂那条 10 处（两次都挂上了、列表变了、文件进了索引、占着「资料」一次，读不了的那一次之后列表里还有它、还占着）；重复挂那条 2 处（两次都没报错，列表、书签、账本原来就不变）；重新授权那条 2 处（重新授权成功了，那一行改叫「别处」、按原名找不到，用例在这里停下）；窗口那条 2 处（等不到提示框）。这个文件另外 12 条照旧通过。
       - **反向核对**：逐处改坏 9 处，各跑一遍 `ExternalFolderMountTests`、`WorkspaceListTests`（20 条），每次跑完恢复（和改之前逐字节一样），9 处都有用例报错：做不出书签时照旧在这次运行里挂上（`mountWithoutBookmark` 的三个分支放回去，4 条报错，16 处）；读不了的也报记不住（1 条）；读得了的也报读不了（4 条）；报错里不是文件夹的显示名（换成整条路径，4 条）；已经挂着的目录做不出书签时不报错、直接当成挂上了（2 条）；重新授权做不出书签时先把等重新授权的那一行连书签取下再报错（2 条）；做不出书签时把开头那一次访问留给表占着再报错（4 条）；做不出书签时照样记一条空书签进偏好再报错（1 条）；窗口吞掉这个错、不弹提示框（1 条）。3E-4 反向核对里「做不出书签的挂载 6 处」随之作废。
       - **读代码看到、没有改的**（**未验证**）：
         - 把文件夹拖进文件面板时，拖来的不是原地的文件表示、而是一个地址（`FileTreeView.handleDroppedFolders` 里 `loadObject(ofClass: URL.self)` 那一路）的，这个地址带不带安全作用域、做不做得出书签没有查过：原来读得了就这次运行里挂着，现在做不出书签就弹「无法打开文件夹」。
         - 「打开文件…」原地打开单篇文稿时，书签只试 `.minimalBookmark`（挂文件夹先试默认选项），做不出也照样打开、登记时不带书签，下次启动这一篇显示要重新授权。照上文「代价」，这条路不动。
         - 做得出书签、但文件夹读不了的，原来就存下书签、挂成一行等重新授权（`reload()` 解析出来读不了），不在这一件里，没有改。
       - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MDMdEModelTests` 240/240（`ExternalFolderMountTests` 15 条到 16 条），`-test-iterations 3` 共 720 次全过。界面回归用例 `testFilePanelContextShareAndPlusMenuCreatePrompt`、`testFileTreeSectionsAndToolbarMenu` 通过（跑之前重启了这台模拟器；两条都点开了文件面板的「＋」、「打开文件夹…」在，前一条新建文稿的「取消」点到了，没有新的 `MDMdE-*.ips`）。Debug（含 UI 测试目标）、Release 模拟器构建各在全新的构建目录里从头构建，零警告（Debug 的日志里唯一一行带 warning 的是 `appintentsmetadataprocessor` 自己的提示），Release 包抽查通过。`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`）。提示框在界面上没有看过：模拟器上要临时改代码才弹得出来（截图和用词待作者定）；真机上什么位置做不出书签没有查过，**未验证**，要看的记在第六节。
  - **作者看过以后定的（2026-12-17）**：作者 2026-12-16 夜到 12-17 凌晨看过第 2、4 件的截图以后定的几处修改。一处一个会话按序做，做完一处在这里补一条。
    - **另存副本以后不再挡文件操作（第 2 件补，`0935541`）**：
      - **作者定的**（2026-12-16，在两个方案里选了这个）：和原件断开的文稿（在别处被删、iCloud 用不了时锁住，`DocumentSession.isDetached`）横幅上的「另存副本」成功以后，改动算已经留下了：这篇不再挡文件操作（删除、改名、移动它或它所在的文件夹，关 iCloud 云盘，拷贝、共享），从标签栏、标签页总览关它、同标签换文稿、前进后退都不再弹补救框，直接放弃；之后在这篇里再改了字，又算没存，又挡、又问（改动不只从键盘来，挂在文本的变化上）。被挡下的提示③（原件已删还有改动）④（iCloud 用不了时锁住的）和横幅一个意思：到那一页点「另存副本」或「关闭标签页」。补救框里的「存一份到斟酌里」照旧是另存后放弃；换 Apple 账号时另存过、之后没再改的不用再另存一份；横幅本身的文字不动；「另存副本」照旧可以点多次、每次另存一份。
      - **做了什么**：`DocumentSession` 新加 `hasUnkeptChanges`（有没留下的改动）：没断开的会话就是 `hasUnsavedChanges`；断开了的，编辑器里的字和最近一次另存进副本的一样就没有。`saveCopyOfCurrentText(into:)` 存下了就记下另存的字（私有的 `latestCopy`，一个 `DocumentSaveSnapshot`），比的时候用它的 `hasUnsavedChanges(in:documentIsDirty: false)`，和比原件时一样按字节比。用到它的四处：`needsAttentionBeforeLeaving`（断开了的看它；关标签页、标签页总览里关、同标签换文稿、前进后退都走这里）；`DocumentSessionPool.closeSessions(under:)` 的两处判断（没有没留下的改动就照「没改动的断开会话」直接放弃）；`flushSaves(under:)`（拷贝、共享前的存盘不管这样的会话）；`forceCloseOrDiscard`（换账号时不再另存一份，直接放弃，提示里不写它）。提示③④的后半句改成「请先在那一页点“另存副本”或“关闭标签页”，然后再试。」（`FileOperationBlocked.unsavedMessage`；措辞等作者定的 Apple 系统 App 口吻统一改；2026-12-17 已改，见本小节末尾「新加的提示按 Apple 口吻改写」那一条）。
      - **施工时定的**：
        - **比字本身，不数改动次数**：另存以后字从哪里来的都一样（打字、听写、粘贴、撤销、写作工具），改回另存时的样子也算留下了（副本里就是这些字）。不靠编辑器的回调，也就不怕哪条路漏报。
        - **副本只对断开了的会话算数**：没断开的原件还写得回去，改动该存进原件。补救框里「存一份到斟酌里」时另一个窗口恰好也开着它，会话会留着没断开；换账号时要是把这一份当成留下了，就会照旧按原路径存盘，正是第 1 件要避免的，所以照样先断开再另存。
        - **记的是另存开头那一刻的字**：另存要等后台写完，这期间字又变了的话，后来的那些不在副本里，照样算没留下。
        - **只记字，不动 UIDocument 的改动标记**：断开了的会话写盘永久锁着，改动标记没清，不会因此排出自动保存；另存以后字又变了，`noteUserEdit()` 在写盘锁着时什么都不做，会话自己的 2 秒自动保存要能编辑才存。用例里等过 2 秒核对过原件没被写。
        - **拷贝、共享前的存盘里，这样的会话在按文件列表找路径之前就跳过**：原件在别处被删、本来就没有改动的断开会话，原来报「“X”的位置已改变，请刷新文件列表后再试。」，现在也不挡了，和关会话那边（没改动的断开会话直接放弃）一致。
        - **补救框里「存一份到斟酌里」存下了也记下**（同一个函数）：紧接着就放弃会话，记不记没差别；另一个窗口恰好也开着它、会话留着的话，那边再关它不再问（改动已经在副本里）。
      - **用例**（`BlockedFileOperationTests` 2 条、`ICloudUnsavedChangesTests` 4 条；「又改了字」不经过键盘，直接改编辑器的文本存储：断开以后编辑区不能打字，这一层照样改得动）：
        - `testDeletedDocumentStopsBlockingFileOperationsOnceSavedAsACopy`（在别处被删）：另存以后离开不问、拷贝共享前的存盘不挡；又改了字：离开要问，删它所在的文件夹被挡下（说明里有“另存副本”“关闭标签页”），拷贝共享前的存盘被挡，等过 2 秒被删的原件没被写回来；再另存一次：删文件夹不挡，这一篇直接放弃，标签页回到起始页，两份副本都在。
        - `testDeletedDocumentClosesWithoutAskingOnceSavedAsACopy`（在别处被删）：另存以后从标签栏关它不问、不进「最近关闭」；另一篇另存以后又改了字，关它又问（原因原件已删）；再另存一次，同标签换文稿不问，会话放弃。
        - `testLockedDocumentStopsBlockingFileOperationsOnceSavedAsACopy`（iCloud 用不了时锁住）：另存以后离开不问；iCloud 恢复以后拷贝共享前的存盘不挡；又改了字：离开要问、存盘被挡（原因 iCloud 用不了）、删文件夹被挡（说明里有「iCloud用不了」和那两个按钮名），等过 2 秒原件还是原来的；再另存一次，删文件夹不挡，这一篇放弃，两份副本都在。
        - `testLockedDocumentClosesWithoutAskingOnceSavedAsACopy`（iCloud 用不了时锁住）：另存以后关它不问、不进「最近关闭」、关的时候不再另存；另一篇另存以后又改了字，关它又问（原因 iCloud 用不了），再另存一次关它不问；原件都没被写。
        - `testAccountChangeDoesNotCopyAgainWhatWasAlreadySavedAsACopy`：换账号时另存过、字没再变的不再另存；另存以后又改了字的照样另存一份（两份副本，后一份带着新改的字）；提示只写后者；原件都不动。
        - `testAccountChangeStillCopiesAnUndetachedDocumentThatHasACopy`：没断开的会话（原件只读、存不进）另存过副本，换账号时照样先断开再另存一份，不按原路径存，提示写它。钉的是原来就有的表现，护着上面「副本只对断开了的会话算数」那一道。
      - **在改之前的实现上**（只用现有接口，不用垫片；最后加的第 6 条另在换回旧源文件的检出里跑）：前 5 条全部失败（30 处）：另存以后离开照样要问 6 处（两条文件操作用例各 2 处，两条关页用例各 1 处）；关页那两条的标签页还在 2 处；拷贝共享前的存盘照样被挡 2 处（被删的报「位置已改变」，iCloud 的报 iCloud 用不了）；说明里没有那两个按钮名 4 处；再另存以后删文件夹照样被挡 10 处（弹了「删除失败」，文件夹还在、会话没关、会话还在池里、标签页还停在那一篇，两条各 5 处）；换账号时另存过的又另存一份 1 处，提示里写了它 1 处；关页那两条等不到会话关掉、停下 4 处（超时和抛出各 1）。「又改了字又挡又问」那几段在旧实现上本来就挡、就问，照样通过。第 6 条在旧实现上通过（钉的是原来就有的表现）。
      - **反向核对**：逐处改坏 12 处，各跑一遍 `BlockedFileOperationTests`、`ICloudUnsavedChangesTests`、`DocumentSessionTests`（54 条；最后一处在补了第 6 条以后重跑，55 条），每次跑完恢复（和改之前逐字节一样），11 处有用例报错：副本不算数 5 条；另存成功不记下 5 条；另存过一次就一直算留下、不看字后来变没变 5 条；离开前照旧看有没存的改动 4 条；关会话照旧看有没存的改动 2 条；拷贝共享前的存盘不跳过 2 条、跳过所有断开了的（还有没留下的改动也不挡）2 条；换账号照旧按有没存的改动另存 1 条；③④两句提示各 1 条；去掉「只认断开了的」那一道 1 条（原来没有用例报错，补了第 6 条才报）。没报错的一处：关会话时「关之前的那笔存盘刚落盘原件就被删了」那一处判断改回去：要没断开的会话先另存过副本、关的那一下才断开，用例走不到，没有补。
      - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MDMdEModelTests` 246/246（240 条加 6 条），`-test-iterations 3` 共 738 次全过；加第 6 条之前另跑过一次 245 条的 3 轮，735 次全过。界面回归用例 `testRenameRightAfterCreateKeepsLatestText`、`testFilePanelContextShareAndPlusMenuCreatePrompt` 通过（跑之前重启了这台模拟器；日志里改名、两次「删除」、「共享」、新建文稿的「取消」都点到了，没有新的 `MDMdE-*.ips`）。增量构建（改过的四个源文件和两个测试文件都重新编译了）零警告。`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`）；这一处不要求从头构建 Debug、Release，没有做（发版前统一做）。
      - **没验证的**：横幅「另存副本」以后关标签页不问、删文件夹不被挡，提示③④的新说明，界面上都没有看过（模拟器没登录 Apple 账号，iCloud 那一种走不到；原件在别处被删要在「文件」App 里删、还得有没存进去的字，没有试）。断开以后编辑区不能打字（`canEdit` 带 `!isDetached`，1B 起），界面上「另存以后又改了字」能从哪条路走到没有查过，用例是直接改文本存储。两个窗口同开一篇的情形只有推理。真机未验证，要看的记在第六节。
      - **读代码看到、没有改的**（**未验证**）：原件在别处被删、另存以后又改了字（还有没留下的改动）时，拷贝、共享报的是「“X”的位置已改变，请刷新文件列表后再试。」而不是提示③：被删的已经不在文件列表里，`flushSaves(under:)` 先按文件列表找路径（第 2 件「读代码看到、没有改的」记过的那一处，没改）。
    - **「打开这篇文稿」用掉空的起始页（第 2 件补，`b41ae7e`）**：
      - **作者定的**（2026-12-17）：文件操作被一篇文稿挡下时，提示框上的「打开这篇文稿」（`WindowModel.openBlockingDocument(_:)`），当前页是一张空的起始页就在这一页打开这篇，和从文件列表打开时用掉空的起始页一样（照 `openFileFromFileTree` 判断「空起始页」的规则，不另写一套），不另开新标签页。其余规则不变：本窗口已有标签页开着它就切过去；会话池里还有会话就用池里的会话（不走 `openFile` 的检查）；会话不在了走 `openFile`；找不到轻提示；设置页开着先收起。
      - **做了什么**：「空的起始页」（停在起始页、没有可以后退的记录，前进的记录不算）原来是 `openFileFromFileTree` 里的一句判断，搬进 `MarkdownCore.BrowserTab.isEmptyStartPage`，从文件列表打开（设成「新建标签页」时）和「打开这篇文稿」都用它，从文件列表打开的表现没变。`openBlockingDocument` 在「本窗口已有标签页开着它就切过去」之后看当前页是不是空的起始页：池里还有会话的，就地换成这篇（收起窄屏的文件面板，走 `openFile` 就地打开用的同一笔 `leaveCurrentDocumentIfNeeded`，显示方式是编辑，路径「前进」栈清掉），不再 `newTab`；会话不在了、文件还在的，`openFile(path, inNewTab: false)`，就是从文件列表在空的起始页上打开的那一条路。当前页不是空的起始页（文稿，或者停在起始页但能后退）照旧新开一个标签页、原来的当前页不动。规则记在 `docs/decisions.md` ADR-007 末尾「2026-12-17 补：「打开这篇文稿」用掉空的起始页」。
      - **施工时定的**：
        - **规则放进 `MarkdownCore`**：是纯规则，`BrowserTab` 本来就在包里（AGENTS.md 规则 1）；一处定义、两个入口共用，包里补单元测试。
        - **不看「从文件列表打开文稿时」的设置**：设成「替换当前标签页」时文件列表什么页都换掉，「打开这篇文稿」照旧只用掉空的起始页、别的页不动。作者说的是空的起始页用掉、其余规则不变，第 2 件定的「不动当前页」对不空的页照旧。
        - **「空」照文件列表原来的判断，只看能不能后退**：从文稿后退回到最前面的起始页（还能前进）算空的，换成这篇以后前进的记录没了，和从文件列表打开一样；开过的文稿被删、那一页换回起始页的，能后退，不算空的，新开一个标签页。
        - **池里那一支就地换页也走 `leaveCurrentDocumentIfNeeded`**：起始页上没有要先安顿的文稿，当场换页。这个标签页正在关（「关闭所有标签页」时在等别的文稿存盘）的话这一下作废、也不另开，和从文件列表打开一样；碰上的机会极小，没另外处理。
        - **池里那一支别的照新开时的做法**：不记进「最近项目」，不调 `retrySessionIfFailed`、`pruneAllUnusedSessions`（起始页上没有离开的会话），这个标签页原来的来源标签页不变（新开时记的是当前页）。
      - **用例**（`BlockedFileOperationTests` 新增 3 条、改写 1 条；包里 `BrowserTabTests` 新增 1 条）：
        - `testOpenBlockingDocumentUsesAnEmptyStartPage`：甲开过又换走、会话只留在池里、来了冲突（磁盘上换了别的字）；新开一个标签页，按钮「返回路径上一级」（默认）开过丙、点「<」（文件面板拉起来）、从边缘侧滑回到起始页（停在起始页、不能后退、还能前进，路径「前进」栈里留着丙）；在这里删甲被挡下，设置页开着时点「打开这篇文稿」：标签页数不变、还是这个标签页、显示池里那个会话（冲突还在、不是从磁盘重新读的）、路径「前进」栈清掉、设置页收起、文件面板收到最低一档、别的标签页不动。会话不在了的丁，在另一个空的起始页上打开：标签页数不变、就在这一页。
        - `testOpenBlockingDocumentOpensANewTabUnlessTheStartPageIsEmpty`（钉原来的表现）：开过的文稿被删、换回起始页的那一页（能后退）新开；当前页是文稿（没有可以后退的记录）也新开；原来那一页都不动。
        - `testOpeningFromTheFileListUsesTheSameEmptyStartPageRule`（钉原来的表现）：从文件列表打开，空的起始页用掉，能后退的起始页新开一个标签页。
        - `testOpenBlockingDocumentShownInAnotherWindow` 改写：这个窗口只有一个空的起始页，第一次就在这一页打开（原来是新开一页、起始页不动）；第二次当前页是甲，新开一页、甲那一页不动。
        - `BrowserTabTests.testEmptyStartPageIsAStartPageWithNothingToGoBackTo`：新标签页是空的；停在文稿上的不是；文稿被删换回起始页的不是；后退回到最前面的起始页是（前进的记录不算）。
      - **在改之前的实现上**（只用现有接口，不用垫片；两个源文件换回改之前的样子跑，跑完逐字节换回）：新增的第 1 条和改写的那条失败，共 8 处：标签页多一个 4 处、当前页不是原来那个标签页 3 处、第一个窗口原来那一页还是起始页（不是甲）1 处；路径「前进」栈那一处在旧实现上通过（新开的标签页本来就是空的）。钉原来表现的两条通过，`BlockedFileOperationTests`、`ICloudUnsavedChangesTests` 其余 15 条通过。包里那条用到新属性，在改之前编译不过，没有跑。
      - **反向核对**：逐处改坏 9 处，各跑一遍 `BlockedFileOperationTests`、`ICloudUnsavedChangesTests`（19 条；改包里的两处另跑包里的 `BrowserTabTests`），每次跑完逐字节恢复，9 处都有用例报错：池里的会话照旧新开 2 条（`UsesAnEmptyStartPage`、`ShownInAnotherWindow`，7 处）；会话不在了的那一支照旧新开 1 条（`UsesAnEmptyStartPage`，2 处）；另写一套判断、停在起始页就算空的 1 条（`OpensANewTabUnlessTheStartPageIsEmpty`，4 处）；就地打开不收文件面板、不清路径「前进」栈各 1 条（都是 `UsesAnEmptyStartPage`）；空的起始页排在「已有标签页开着就切过去」前面 2 条（`FollowsAnExternalRenameAndSaysWhenItIsGone` 和 `ICloudUnsavedChangesTests.testDocumentLockedWhileICloudWasUnavailableBlocksFileOperationsWithThatReason`）；从文件列表打开不再用掉空的起始页 1 条（`OpeningFromTheFileListUsesTheSameEmptyStartPageRule`，3 处）；包里 `isEmptyStartPage` 不看能不能后退：包里 1 条、App 2 条（6 处），不看停在哪一页：包里 1 条、App 1 条（2 处）。
      - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MarkdownCore` 292/292（新增 1 条）；`MDMdEModelTests` 249/249（246 条加 3 条），`-test-iterations 3` 共 747 次全过；改定用例之前另跑过一次 248 条的 3 轮，744 次全过。界面回归用例 `testRenameRightAfterCreateKeepsLatestText`、`testFilePanelContextShareAndPlusMenuCreatePrompt` 通过（跑之前重启了这台模拟器；日志里「新建文稿」「创建」「重新命名」、两次「删除」、「共享」、「取消」都点到了，没有新的崩溃日志）。增量构建（改过的两个源文件和 App 的测试文件都重新编译了）零警告，包里 `swift test` 的构建也零警告。`verify.mjs`、语言服务的测试没有重跑（没改 `src/`）；这一处不要求从头构建 Debug、Release，没有做（发版前统一做）。
      - **没验证的**：界面上没有看过「打开这篇文稿」就地打开（提示框要有冲突、存不进或原件被删才弹得出来，模拟器上没有造）；就地换页的动画、iPad 两个窗口、横屏都没看过；真机未验证，要看的记在第六节。
      - **读代码看到、没有改的**（**未验证**）：横屏手机（紧凑高度）浮层边栏开着时，「打开这篇文稿」只有会话不在了、走 `openFile` 的那一支会收起浮层边栏（`openFile` 里 `overlayAutoDismissID += 1`）；切到已开着它的标签页、打开池里的会话（新开或就地）两支都不收，新开那一支改之前就这样。
    - **迁完之前在新路径上又打开不另开一份（第 3 件补①，`8ad3543`）**：
      - **作者定的**（2026-12-17，第 3 件「读代码看到、没有改的」第一条定要修）：在「文件」App 里改名、移动开着的文稿以后，到斟酌迁移完成以前（会话记着 `addressBeforeExternalMove`），在新路径上又打开这篇（重新扫描完以后文件列表里出现新路径，点它；或者链接、最近项目、另一个窗口），不另开第二份会话、不丢字：按新路径也认出这个正在搬的会话，借出同一个会话；迁移完成以后所有标签页都在新路径上、同一个会话。不要因此让别的文件误认这个会话，只认它现在真的指着的那个文件。
      - **做了什么**：`DocumentSessionPool.existingSession(for:)` 在池里没有这个路径时，到正在搬的会话（记着搬走之前的地址、池里的键还是旧路径）里找现在打开的就是这个路径在索引里对着的文件的那一个（新加的私有 `movingSession(openingFileAt:)`，用 `matchesFile(at:)` 比），借出它；原来直接返回 nil。窗口取会话（`WindowModel.documentSession(for:)`）原来就对记着搬走之前地址的会话直接取回、登记这个窗口的回调（第 3 件），没改代码：从文件列表、链接、最近项目、另一个窗口打开新路径，借到的都是同一个会话，不再另开；迁移（`migrateActiveSession`）时新路径上没有另开的会话要放弃，`broadcastPathRewrite` 再把旧路径上的标签页改到新路径。迁移的时机、什么时候清搬走之前的地址都没改；另外只改了四处注释（`DocumentSession.addressBeforeExternalMove`、`WindowModel.documentSession(for:)`、`SharedAppStore.handleExternalDocumentMove`、`migrateActiveSession`）。规则记在 `docs/decisions.md` ADR-007 末尾「2026-12-17 补：迁完之前在新路径上又打开，借出正在搬的会话」。
      - **施工时定的**：
        - **改在会话池按路径找会话的那一处**，不只在窗口取会话时认：离开和关页前的检查、标签页总览的摘要和截图、查找、「打开这篇文稿」都经 `existingSession(for:)`，这一小段里按新路径找到的都是同一个会话。
        - **只认正在搬的会话，只看它现在打开的文件**：比的是会话现在打开的文件（`matchesFile(at:)`），不是搬走之前的地址；没在搬的会话照旧只按自己的键认。别的文件的路径借不到它，两篇同时在搬的各借各的。同一个文件同时挂在两个逻辑路径下、又不在搬的情形（读代码推的：原地打开的外部文稿，后来又挂上了它所在的文件夹）该不该共用一个会话没定过，这一处不碰。
        - **不在池里给新路径另记一个键**：池里按键做的事（关会话的文件操作、修剪、放弃改动、换账号另存）都得改成认一个会话两个键，关掉时漏清一个键，就会把已经关掉的会话借出去。只在找的时候认，迁移时它自然落到新路径上。
        - **修剪会话不改**：旧路径上的标签页都没了、只在新路径上开着时（例如同一个标签页换过去），修剪按池里的键（旧路径）看它不在用。非活跃缓存放得下（最多 6 个）就留着，用例里就是这样；放不下时先存好再关，新路径上的标签页换成重新打开的会话：字已经存进去，同一时刻也只有一个 `UIDocument`，只是不再是同一个会话。真机上这一小段很短，还要碰上缓存放满，没有为它改修剪的规矩。
        - **测试里怎么停在这一小段**：正常情况下这一小段只在迁移那一笔的重新扫描套上索引、到它接着迁移之间，隔着几个主线程任务，测试插不进去。用例照窗口的做法先在会话池里开好这一篇，只把移动回调换成记下来（测试里的 `HeldMoves`），测试自己先重新扫描一次（文件列表里有了新路径），做完要做的事再调 `handleExternalDocumentMove`（和窗口交给会话的回调调的是同一个）。没有给正式代码加测试用的钩子。
      - **用例**（`ExternalDocumentMoveTests` 新增 4 条，「迁完之前在新路径上又打开」一节）：
        - `testOpeningTheNewPathBeforeTheMoveIsHandledBorrowsTheMovingSession`：改名以后、迁移之前，同一个窗口从文件列表打开新路径（默认开新标签页）：取到的是正在搬的会话，会话池按新路径找到的也是它；新标签页上打的字迁完以后还在，两个标签页都在新路径上、同一个会话，会话池里只有它一个；存进新地址，旧地址上没有冒出文件。
        - `testReplacingTheOldPathTabWithTheNewPathKeepsTheMovingSession`：设成「替换当前标签页」，开着旧路径的那一页从文件列表换到新路径：离开时没存的字存进了新地址；旧路径不再有标签页指着它、它也没被修剪掉，按新路径借出的还是它；接着打的字迁完以后还在，还是这一个标签页，会话池里只有它一个。
        - `testTwoWindowsOpeningTheOldAndNewPathsShareTheMovingSession`：第一个窗口在移动之前就开着旧路径，挪进子文件夹以后，第二个窗口从文件列表打开新路径（用掉空的起始页）：同一个会话，两个窗口打的字都在；第二个窗口从打开到迁完，每次重新读都取到它（`SessionLookupWatcher`）；迁完两个窗口都在新路径上，会话池里只有它一个，存进新地址。
        - `testOnlyTheFileAMovingSessionNowOpensBorrowsIt`：两篇同时在搬、都还没迁，各自的新路径借出各自的会话；同一个文件夹里没在搬的乙借不到正在搬的会话，另开自己的；迁完各在各的新路径上，一篇一个会话。
      - **在改之前的实现上**（只用现有接口，不用垫片；四个源文件换回改之前的样子、只留新的测试文件，跑完逐字节换回）：新增的 4 条全部失败，共 18 处：在新路径上取到的不是正在搬的会话 8 处（窗口取到的 5 处、会话池按新路径找到的 3 处）；新路径上取到的那一份在迁移时被放弃 3 处；新路径上打的字迁完以后不在会话里 3 处、存盘以后不在文件里 3 处；第二个窗口迁完之前重新读时取到的是另开的那一份 1 处。乙另开自己的会话那几处、第 3 件原来的 4 条在旧实现上通过。
      - **反向核对**：逐处改坏 3 处，各跑一遍 `ExternalDocumentMoveTests`、`PreviewTabTests`、`BlockedFileOperationTests`、`DocumentSessionWindowTests`、`WindowModelTests`（52 条），每次跑完恢复（和改之前逐字节一样）：按路径找会话时不认新路径（改回原来的直接返回 nil）：新增的 4 条报错，18 处，和旧实现上一样；认新路径时不看会话现在打开的是不是这个文件：1 条报错（`testOnlyTheFileAMovingSessionNowOpensBorrowsIt`，6 处：乙借到了正在搬的会话，丙的新路径借到了甲的会话）；不看会话是不是正在搬、现在打开的是这个文件就借出：没有用例报错，只在同一个文件同时挂在两个逻辑路径下、又不在搬时才有差别（见上面「施工时定的」），那种情形该怎样没定，没有补用例钉住。
      - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MDMdEModelTests` 253/253（249 条加 4 条），`-test-iterations 3` 共 759 次全过。界面回归用例 `testRenameRightAfterCreateKeepsLatestText`、`testFilePanelContextShareAndPlusMenuCreatePrompt` 通过（跑之前重启了这台模拟器；日志里「新建文稿」「创建」「重新命名」、两次「删除」、「共享」、「取消」都点到了，没有新的崩溃日志）。增量构建（改过的四个源文件和测试文件都重新编译了）零警告。`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`）；这一处不要求从头构建 Debug、Release，没有做（发版前统一做）。
      - **没验证的**：界面上没有看过：这一小段在模拟器上也只有几个主线程任务那么长，界面上点不进去，要临时改代码把迁移推后才看得到，没有做；真机、真的「文件」App、iPad 两个窗口、iCloud 文稿都没试过，要看的记在第六节。
      - **读代码看到、没有改的**（**未验证**）：
        - 按池里的键找会话的几处，这一小段里按新路径找不到借出去的会话（键还是旧路径）：在新路径上改名、移动、删除它，文件操作不会先关掉它（`closeSessions(under:)`）；拷贝、共享前不先存它（`flushSaves(under:)`）；在新路径那一页关页弹补救框、选「放弃更改」时按新路径放弃不到它（`discardAndRemove(prefix:)`）；关页、换页前看「别处还开着它」也按路径（`isDocumentReferencedOutside`），开着旧路径的那一页不算。真机上要在这一小段里点下去才碰得上。
        - 从文件列表打开新路径时，不会切到已经开着旧路径的那个标签页（`tab(showingDocument:)` 按路径比），迁完以后同一个窗口里有两个标签页开着同一篇。
        - 收到移动通知之前那一瞬（系统已经换了文件地址、会话还不知道自己被搬了）在新路径上打开的，照旧另开一份，迁移时被放弃（第 3 件记的「没处理的一瞬」，没改）。
        - 借出去的会话逻辑路径还是旧的：迁完之前在新路径那一页点相对链接，按旧路径的目录解析（第 3 件记过）；跨根文件夹搬的，这时粘贴图片用的是旧路径所在根文件夹的附件设置（附件本身放在文稿现在所在的文件夹旁边）。
    - **迁完之前连着搬两次不当成已删除（第 3 件补②，`05b7e53`）**：
      - **作者定的**（2026-12-17，第 3 件「读代码看到、没有改的」第二条定要修）：在「文件」App 里连着搬两次（改名以后马上又移动，第一次的重新扫描还没完），第一次的处理（`SharedAppStore.handleExternalDocumentMove`）在索引里找不到第一个新地址，把会话判成「已在别处被删除」（断开、出横幅）；第二次的处理再把这个已经断开的会话迁到最后的位置，横幅却说被删了，文件其实还在。改成判删除之前看会话现在指着的文件：它又搬过了（第一次的新地址已经不是它现在的地址），这一次不判删除，交给后一次的处理（或直接按它现在的地址迁），最后迁到最终位置、不断开、不出横幅、同一个会话、字不丢；真的被删（挪出工作区、进废纸篓、文件不在了）照旧判删除。和第 3 件的「迁完之前又搬了一次的，留最早的那个地址」配合好：旧路径在两次处理之间一直认得这个会话。
      - **做了什么**：`handleExternalDocumentMove` 重新扫描完、按这一次的新地址查索引之前，看开头取下的会话：还在搬（记着搬走之前的地址），现在打开的却已经不是这一次的新地址（`matchesFile(at:)`），就是迁完之前又被搬了一次，后面还有一次通知带着它现在的地址。这一次直接返回：不迁、不判删除，也不清搬走之前的地址（结束时清地址的 `defer` 改成交给后一次时不做），由后一次迁到最后的位置、改标签页、清地址。两次处理之间旧路径照样认得这个会话（第 3 件），按最后的路径借出的也是它（第 3 件补①）。真的没了的照旧：后来挪出工作区的由后一次判删除，挪进废纸篓的收到那次通知时就判了，搬了以后在别处被直接删掉、没有通知的，会话打开的还是这一次的新地址，照旧判删除。原地打开的外部文稿那一支没动。另外只改了注释（`handleExternalDocumentMove` 的说明、`DocumentSession.addressBeforeExternalMove`、`finishExternalMove()`）。规则记在 `docs/decisions.md` ADR-007 末尾「2026-12-17 补：迁完之前又搬了一次，前一次交给后一次处理，不判成删除」，写用例时踩到的 UIDocument 的坑记在 `docs/pitfalls.md`「剪贴板、拖放与文件」。
      - **施工时定的**：
        - **交给后一次，不在这一次直接按它现在的地址迁**：后一次的通知带着它现在的地址，照常重新扫描、迁移、改标签页（还有「最近项目」、收藏）、判删除，一处做完；这一次再迁一遍就是两处做同一件事，后一次按旧路径又找不到会话，谁来清搬走之前的地址也要另想。
        - **放在按这一次的新地址查索引之前，不只在判删除之前**：第一个新名字马上被别的文件占了（或者这一次的重新扫描没赶上第二次移动，读代码推的），按这个地址在索引里找到的不是这个会话打开的文件，迁过去就停在别人的路径上，后一次按旧路径找不到会话，最后既不在最终位置，占了名字的那一篇也打不开（旧实现上就是这样，用例 `testAnotherFileTakingTheFirstNewNameDoesNotGetTheMovingSession`）。
        - **比的是会话现在打开的那个文件，不看这一次的新地址上还有没有文件**：搬了一次以后在别处被直接删掉、没有通知时，新地址上也没有文件，当成又搬了一次就等不来后一次，会话一直不断开（反向核对 M4）。比的用 `matchesFile(at:)`，同一个文件的不同写法也认。
        - **只对还在搬的会话（记着搬走之前的地址）这样做**：「后面还有一次通知」要有凭据，就是会话收到过移动通知、还没处理完，之后它打开的文件又变了。没收到过通知的会话照旧按这一次的新地址处理。先写的版本只看「现在打开的不是这一次的新地址」，整套 `MDMdEModelTests` 3 轮里 `DocumentSessionTests` 两条 1B 的用例（`testExternalMoveOutOfWorkspaceMarksSessionDeletedRemotelyAndKeepsBanner`、`testLeaveAfterMovingOutPromptsInsteadOfDiscarding`）每轮都失败（共 18 处）：它们用不协调的 `moveItem` 挪文件、直接调 `handleExternalDocumentMove`，会话没收到通知、打开的还是搬走之前的地址，被当成又搬了一次，不判删除了。加了这一条以后通过，这两条用例没改。已经和原件断开的会话（比如第二次挪进了废纸篓，收到那次通知时就判了）也不记地址，照旧走下面。
        - **原地打开的外部文稿那一支没改**：它不查索引，问题出在别处（见下面「读代码看到、没有改的」第一条）。
        - **测试里怎么停在「两次通知都到了、一次都没处理」**：照第 3 件补①的 `HeldMoves` 把两次通知都记下来，新加的 `migrateNext` 一次处理一次，中间看一眼。这是两次处理合用一次重新扫描、前一次先恢复的那种先后，旧实现上出错的就是它；后一次先恢复的那种，旧实现上本来就对（前一次按旧路径找不到会话），没有单写用例。没有给正式代码加测试用的钩子。
      - **用例**（`ExternalDocumentMoveTests` 新增 4 条，「迁完之前又搬了一次」一节，8 条到 12 条）：
        - `testMovedTwiceBeforeTheFirstMoveIsHandledEndsAtTheLastPlace`：改名、紧接着挪进子文件夹，两次通知都到了才处理。第一次处理完：没断开（不出横幅）、没迁、搬走之前的地址还留着（最早的那个），旧路径取得到这个会话，按最后的路径借出的也是它；中间又打了字。第二次处理完：在最后的路径上、同一个会话、没断开、地址清掉，会话池里只有它一个，前后打的字都在，从头到尾文稿页每次重新读都取得到它（`SessionLookupWatcher`）；存进最后的地址，原地址和中间的地址上都没有冒出文件。
        - `testRenamedAndRenamedBackBeforeTheFirstMoveIsHandledStaysPut`：改名以后马上改回原名：不判删除，一直在原路径上、没断开，处理完不再记着地址，字存进原来的文件。
        - `testAnotherFileTakingTheFirstNewNameDoesNotGetTheMovingSession`：改名、又挪进子文件夹以后，第一个新名字被另一篇占了：第一次不迁过去，最后迁到最终位置；占了名字的那一篇另开自己的会话、内容是它自己的，没被改写。
        - `testMovedAndThenReallyGoneStillEndsAsDeleted`（钉原来的表现）：改名以后又挪出所有工作区、又挪进废纸篓、在别处被直接删掉（没有通知），三篇最后都判成在别处被删除：标签页留在原页、取得到会话、字还在、不再记着地址，原地址和第一个新地址上都没有冒出文件。两处不让文件自己回来：字先存好再搬（会话停笔两秒自己存一次；编辑器在下一轮主队列才把改动交给会话，等它交完再存），丁等 UIDocument 把文件从改名那一次收回来再删（`documentState` 放开 `.editingDisabled`）。先写的版本没等，第二次在旧实现上跑时丁被 UIDocument 写了回来（系统日志「document deleted by writer, so initiating save」）、迁到了第一个新名字上，用例失败；加了等待以后这一条在新旧实现上各连跑 10 次都过，系统日志里没有再出现这一句。
      - **在改之前的实现上**（只改了测试文件，用的都是现有接口，不用垫片；先写用例、在没改的实现上跑，最后的测试文件另在两个源文件换回改之前的检出里跑过，跑完逐字节换回）：新增的前 3 条失败，共 15 处：连着搬两次那条 6 处（第一次处理完就判成删除、搬走之前的地址被清掉、按最后的路径借不到，最后仍和原件断开、存不进、最后的地址上不是打的字）；改回原名那条 4 处（第一次处理完判成删除，最后仍断开、存不进、原来的文件里不是打的字）；名字被占那条 5 处（第一次迁到了占了名字的那一篇的路径上、会话池那个路径上是它，最后停在那一篇的路径上、按最终路径取到的不是它、占了名字的那一篇打不开）。钉原来表现的那条和第 3 件原来的 8 条通过。
      - **反向核对**：逐处改坏 6 处，各跑一遍 `ExternalDocumentMoveTests`、`PreviewTabTests`、`DocumentSessionTests`、`BlockedFileOperationTests`、`DocumentSessionWindowTests`、`WindowModelTests`（95 条），每次跑完恢复（和改之前逐字节一样），5 处有用例报错：不交给后一次（改回原来的做法）：新增的前 3 条，15 处，和旧实现上一样；交给后一次时照样清地址：连着搬两次那条（4 处：地址被清掉、两次处理之间旧路径取不到会话、按最后的路径借不到、文稿页重新读时取不到）；只在判删除之前看：名字被占那条（5 处）；按这一次的新地址上还有没有文件判断：名字被占那条（5 处）和钉原来表现那条（2 处：丁没判成删除、一直记着地址）；不看会话是不是还在搬（就是先写的版本）：`DocumentSessionTests` 那两条 1B 的用例（6 处）。没报错的一处：按地址写法比（`==`）代替 `matchesFile(at:)`，模拟器上系统交来的新地址和 UIDocument 换上的写法一样，只有写法不同（`/private/var` 和 `/var` 这类）时才有差别，没有造出来。
      - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MDMdEModelTests` 257/257（253 条加 4 条），`-test-iterations 3` 共 771 次全过。界面回归用例 `testRenameRightAfterCreateKeepsLatestText`、`testFilePanelContextShareAndPlusMenuCreatePrompt` 通过（跑之前重启了这台模拟器；日志里「新建文稿」「创建」「重新命名」、两次「删除」、「共享」、「取消」都点到了，没有新的崩溃日志）。增量构建（改过的两个源文件和测试文件都重新编译了）零警告。`MarkdownCore`、`verify.mjs`、语言服务的测试没有重跑（没改包和 `src/`）；这一处不要求从头构建 Debug、Release，没有做（发版前统一做）。
      - **没验证的**：界面上没有看过：两次处理之间这一小段在模拟器上也只有几个主线程任务那么长，「文件」App 也开不了；真机、真的「文件」App、iCloud 文稿都没试过，要看的记在第六节。两次处理合用一次重新扫描、后一次先恢复，第一次的重新扫描在第二次移动之前就套上了，系统已经换了地址、还没把第二次通知交到主线程，这几种先后是读代码推的，没有用例。
      - **读代码看到、没有改的**（**未验证**）：
        - 原地打开的外部文稿连着搬两次、第一次的处理还没完：那一支不查索引，第一次的处理在重新扫描之前就把登记表里的旧路径换成第一个新名字；第二次的处理按旧路径认不出它是外部文稿，走工作区那一支，按最后的地址查不到（原地打开的不在这一查里），后一次先恢复的话判成删除，否则会话停在第一个新名字的逻辑路径上、登记表指着已经不在的第一个新地址。两次通知都到了才开始处理的，第一次也按第一个新地址登记（书签解析出来的是最后的位置，和这一次的新地址对不上，就用这一次的新地址）。要修得把同一篇的几次处理排成队，比这一处大，没改。
        - 系统已经把文件搬到最后的位置、第一次的重新扫描也看到了，却还没把第二次移动告诉这篇文稿（`UIDocument.fileURL` 还是第一个新地址）的那一瞬：照旧判成删除，后一次再把断开的会话迁到最后的位置（同第 3 件记的「没处理的一瞬」）。
        - 已经和原件断开的会话不交给后一次：第二次挪进了废纸篓、第一个新名字又马上被别的文件占了，第一次的处理照旧把这个断开的会话迁到那一篇的路径上（原来就这样，要三件事挤在一次重新扫描里才碰得上）。
        - UIDocument 把文件让给写入方（协调移动）以后要过约 0.5 秒才收回来，收回来时文件不在就自己存一份回去（上面用例里踩到的，记进 `docs/pitfalls.md`）：这一小段里文件在别处被直接删掉，会冒出来一个；斟酌判成删除、锁住写盘以后不会再这样（`contents(forType:)`、`writeContents` 在锁住时抛错，读代码推的）。连着两次协调移动没有这样（连着搬两次那条用例里中间的地址上没有冒出文件）。
    - **iCloud 不可用时移除 iCloud 收藏也推上云端（第 4 件补，`514aeb3`）**：
      - **作者定的**（2026-12-17，第 4 件「读代码看到、没有改的」第一条定要修）：iCloud 不可用（容器接不上、映射表为空）时，用户在这台设备上把一条 iCloud 收藏移除（起始页长按「从个人收藏中移除」、文件列表取消收藏），原来推不上云端（容器不可用时不推）；开着「同步设置与个人收藏」的话，iCloud 恢复以后它按云端记录又回来，要再移除一次。改成这种时候也推上云端，对不在映射表里的 `iCloud:` 路径去掉前缀换算成规范路径（`canonicalPath(forLogicalPath:)` 已经这样做），本机、外部文件夹的收藏照原来的规则换算；恢复以后不回来。关 iCloud 云盘、换 Apple 账号时清本机列表里的 iCloud 收藏照旧不推（那是本机的清理，不是用户移除），不能因为这次改动被推上去；收藏同步关着时照旧不推。
      - **做了什么**：`SharedAppStore.favorites` 改了以后，iCloud 状态是不可用（`.unavailable`：容器接不上、没登录两种）时走新的 `pushICloudFavoriteChangesWhileICloudIsUnavailable(from:)`，把本机列表这一次的改动套到云端此刻的记录上写回去：规则在 `MarkdownCore.ICloudFavoriteCodec.canonicalFavorites(applyingLocalChangesFrom:to:onto:roots:)`，同步对象新加 `CloudPreferencesSync.pushICloudFavoriteChanges(_:)`，拿本机缓存里此刻的收藏记录来套，交回的记录照旧经 `pushICloudFavoritesIfNeeded` 写上去。移除的从记录里去掉，收藏回来的插到最前面，记录里别的条目和先后不动；换算用 `canonicalPath(forLogicalPath:)`（不可用时映射表是空的，`iCloud:` 路径去掉前缀）；只改了本机工作区、外部文件夹的收藏不写；记录不用改不写，不写空数组。别的状态照旧（容器接好整份推，连接中、关着不推）；恢复以后照旧按云端记录并一次（`mergeRemoteICloudFavorites` 没改），移除的已经不在记录里，不回来。规则记在 `docs/decisions.md` ADR-007 末尾「2026-12-17 补：iCloud 不可用时移除 iCloud 收藏也推上云端，只推这一次的改动」。
      - **施工时定的**：
        - **只推这一次的改动、套到云端此刻的记录上，不整份推本机列表**：作者原话按字面是把本机列表整份换算了推上去，换算照这么做了，但不能整份推：不可用的时候本机列表不和云端记录并（第 4 件定的，只在容器接好、索引跟上以后并），别的设备这期间收藏的、取消收藏的只在云端记录里。整份推上去，别的设备新收藏的被抹掉（那边下次并云端记录时跟着去掉），取消了的又回来；这时只改一条本机工作区的收藏也会推；换账号清过本机列表以后再改一条本机的收藏，就把清空了的列表推了上去，正是作者说的「不能因为这次改动被推上去」。反向核对 M2 把这一支改成按字面整份推，这三样都量到了。
        - **收藏回来的也推**（插到云端记录最前面，和新收藏置顶一致）：不可用的时候开着的标签页上（例如和原件断开、还有没存改动的那一篇）地址栏、底栏菜单里能点「添加到个人收藏」。只推移除的话，移除以后又收藏回来，恢复以后按云端记录并时它会被去掉。
        - **大小写只差一点的算同一条**：本机列表里的那一条可能已经换成了本机文件的写法（第 4 件「文件到了以后重新换算」），云端记录里还是原来的写法；按写法精确比的话移除不掉，恢复以后合并不区分大小写地认本机的文件，它又回来。iCloud 按不区分大小写判重（ADR-007「文件名大小写规则」），不会有两条只差大小写的不同文件。
        - **照本机缓存里此刻的值来套，不照 `remoteCanonicalFavorites`**（最近一次处理过的通知）：写回去盖掉的就是缓存里这一份，别的设备的改动已经进了缓存、通知还没处理时也不会被盖掉（反向核对 M5）。真的 KVS 里缓存和通知的先后没有查过，用例里是假的键值存储。
        - **只对 `.unavailable` 这样推**：`.disabledByUser`（关着）、连接中照旧不推。作者定的范围是「容器接不上、映射表为空」；关着的时候本机列表里的 iCloud 收藏在关的那一下已经清掉了，正常碰不上；连接中移除的照旧会回来（见下面「读代码看到、没有改的」）。
        - **规则放进 `MarkdownCore`**：纯规则，带单元测试（AGENTS.md 规则 1）；同步对象只多一个「照缓存来套」的入口，`SharedAppStore` 只决定什么时候走这一支。
        - **清理不推、同步关着不推靠原来的几道**：清本机列表不推靠原来的 `withoutPushingToCloud`（新的一支同样先看它），清过以后的改动只看那一次改了哪几条，碰不到已经清掉的；收藏同步关着有两道（`SharedAppStore` 的 `syncsPreferencesWithICloud` 和同步对象的 `isActive`），前一道是重复的（反向核对 M4 没有用例报错），留着和整份推的那一支写法一样。
        - **测试里怎么造**：iCloud 不可用是把容器解析换成返回 nil 再重新连接（落定成 `.unavailable(.containerUnavailable)`）；换账号照同步服务里的先后，先调 `onIdentityDidChange`、再重新连接；「通知还没处理」是直接改假键值存储的缓存、晚一步再调 `handleExternalChange`。等一轮状态处理做完：「最近项目」里放一条不存在的本机路径，状态落定以后的处理会清掉它（换账号清的只是 iCloud 那几条，清不到它），并云端记录紧跟在后面、在同一段同步代码里。没有给正式代码加测试用的钩子。
      - **用例**（`FavoriteKeepingTests` 新增 4 条，「iCloud 用不了时移除」一节，8 条到 12 条；包里 `ICloudSyncStateTests.swift` 新增 `ICloudFavoriteChangesWhileUnavailableTests` 6 条）：
        - `testRemovingICloudFavoritesWhileICloudIsUnavailableReachesTheCloud`：开着同步、容器接好并过云端记录以后 iCloud 不可用了（映射表空了，收藏灰着，什么都没写）；长按移除文件夹里的文稿、容器根目录的散稿、文件夹本身，每移除一条就推上云端，云端记录里没有了、别的条目和先后不动；恢复以后按云端记录并一次，移除的都不回来，云端记录不变。
        - `testChangesWhileICloudIsUnavailableKeepWhatOtherDevicesDidMeanwhile`：不可用期间别的设备收藏了丙、取消了甲（通知到了，本机列表不并）；取消、再收藏本机的文稿不写；又收藏了丁（进了缓存、通知还没处理）；移除乙只去掉乙，丙、丁还在、甲不回来；移除别的设备已经取消了的甲，不写；恢复以后丁、丙进来（灰着），甲、乙都不在。
        - `testFavoritingAgainWhileICloudIsUnavailableReachesTheCloud`：不可用时移除乙又收藏回来：收藏回来也推，插在云端记录最前面；恢复以后乙还在。
        - `testClearingOnDriveOffOrAccountChangeAndSyncOffStillWriteNothing`（钉原来的表现）：不可用时关「使用iCloud云盘」、换账号以后新账号的容器接不上：清本机列表不写，之后取消、再收藏本机的文稿也不写，云端记录不变；收藏同步关着时不可用期间移除 iCloud 收藏不写。
        - 包里 6 条：移除的去掉、别的设备的改动留着；只改本机、外部文件夹的收藏（换了先后也一样）不用写；云端记录不用改、云端没有记录时不写（不写空数组）；新收藏的插到最前面、已有的不重复加；大小写只差一点的算同一条；映射表里有的照表换算。
      - **在改之前的实现上**（只用现有接口，不用垫片；先写用例、在没改的实现上跑，最后的测试文件另在三个源文件换回改之前的检出里跑过，跑完逐字节换回）：新增的前 3 条失败，共 11 处：移除那条 4 处（移除乙以后、移除三条以后云端记录都没变；恢复以后乙、散稿、「笔记」回到列表最前面；恢复以后云端记录还是原来的四条）；别的设备那条 4 处（移除乙、移除甲以后云端记录里乙都还在；恢复以后乙回来；云端记录里乙还在）；收藏回来那条 3 处（移除、收藏回来、恢复以后云端记录一直是原来的样子）。钉原来表现的那条和这个文件原来的 8 条、`SharedAppStoreCloudStateTests` 28 条、`ICloudSyncTests` 19 条通过。包里的 6 条用到新函数，在改之前编译不过，没有跑。
      - **反向核对**：逐处改坏 11 处，各跑一遍 `FavoriteKeepingTests`、`SharedAppStoreCloudStateTests`、`ICloudSyncTests`（59 条），改包里的另跑包里全部 298 条，每次跑完恢复（和改之前逐字节一样），10 处有用例报错：M1 不分不可用、照旧只在容器接好时推（改回原来的做法）：3 条，11 处，和旧实现上一样；M2 不可用时照字面整份推本机列表：2 条，8 处：别的设备那条 6 处（取消、再收藏本机的文稿就写了云端；移除乙以后云端记录只剩甲，丙、丁没了、别的设备取消的甲回来了；移除甲又写了一次、云端记录成了空的；恢复以后丁、丙不在列表里；云端记录是空的），清理那条 2 处（换账号清过本机列表以后取消、再收藏本机的文稿，把空列表推了上去，云端记录被清空）；M3 不可用时不看「这次改动不往云端推」：清理那条，2 处（不可用时关「使用iCloud云盘」，清本机列表那一下就推了，云端记录被清空）；M5 照 `remoteCanonicalFavorites` 来套、不照缓存此刻的值：别的设备那条，4 处（丁被盖掉）；包里六处：大小写不一样的不算同一条（包里 1 条，2 处；App 侧用例没造大小写不一样的）、新收藏的接在最后（包里 1 条，App 收藏回来那条）、整份换成本机列表（包里 4 条，App 别的设备那条，5 处）、不用改时也交回（包里 3 条；App 没有报错，`pushICloudFavoritesIfNeeded` 自己跳过和云端一样的）、只管移除（包里 1 条，App 收藏回来那条）、只管新收藏（包里 4 条，App 3 条，11 处）。没报错的一处：M4 不可用时不看收藏同步开没开，同步对象自己的 `isActive` 挡着（关着同步时不在 `.active`），这一道是重复的。
      - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MarkdownCore` 298/298（292 条加 6 条），零警告；`MDMdEModelTests` 261/261（257 条加 4 条），`-test-iterations 3` 共 783 次全过（最后的代码上跑的；扩写「别的设备」那条之前另跑过一次，也是 783 次全过）。界面回归用例 `testRenameRightAfterCreateKeepsLatestText`、`testFilePanelContextShareAndPlusMenuCreatePrompt` 通过（跑之前重启了这台模拟器；日志里「新建文稿」「创建」「重新命名」、两次「删除」、「共享」、「取消」都点到了，没有新的崩溃日志）。增量构建（改过的三个源文件和测试文件都重新编译了）零警告。`verify.mjs`、语言服务的测试没有重跑（没改 `src/`）；这一处不要求从头构建 Debug、Release，没有做（发版前统一做）。没有界面改动，没有截图。
      - **没验证的**：真机、真的 iCloud 键值存储、两台设备上都没试过（另一台设备上这一条随后也没有了、恢复以后不回来，只有模型测试），要看的记在第六节。真机上什么操作会让容器接不上而 Apple 账号还在没有查过（第 4 件记过）；没登录（`.notSignedIn`）也算不可用、同样这样推，读代码推的：身份令牌变成 nil 时先走换账号那一路，本机列表里的 iCloud 收藏已经清掉，多半碰不上。真的键值存储里缓存和通知谁先谁后没有查过。
      - **读代码看到、没有改的**（**未验证**）：
        - iCloud 连接中（冷启动、重新连接的那一小段）移除 iCloud 收藏：照旧不推（连接中不推），容器接好以后按云端记录并回来，要再移除一次。和这一处是同一类，作者定的范围是「不可用」，没改。
        - 不可用的时候不并云端记录（第 4 件定的）：这段时间里别的设备新收藏的不进起始页、取消的还灰着留在起始页上，恢复以后才跟上。
        - 第 4 件记过的「推回云端时不在映射表里的 `iCloud:` 路径直接去前缀，顶级文件夹在本机的名字带序号时会换算错」：不可用时映射表总是空的，这样的一条（`iCloud:笔记 2/…`）去前缀以后对不上云端记录里的「笔记/…」，移除推不掉。理论上的情形，没有处理。
    - **界面文字里的「改动」换成「更改」（用词，2026-12-17）**：
      - **作者定的**（2026-12-17）：和系统 App 一致，界面文字里的「改动」一律换成「更改」（约 20 处，含 3E-6 以前就有的 1B 补救框、冲突提示、换账号提示等），单独一个提交。这一处只换这个词，顺带把句子顺一顺（按 Apple 的说法），别的用词（「用不了」统一成「不可用」、3E-6 新加的提示按系统 App 的口吻改写等）留给后面几处。代码注释、标识符、日志、计划和 ADR 里叙述性的「改动」不改，文档里用「」引的界面原文跟着改。
      - **做了什么**：界面上用户看得到、听得到的文字里的 24 处「改动」（`DocumentTabView` 1 处、`WorkspaceShell` 12 处、`DocumentSessionPool` 4 处、`SharedAppStore` 4 处、`WindowModel+Navigation` 3 处），连同斟酌另存的副本的文件名（`MarkdownCore.BackupFileName.unsavedCopy`），都换了，见下表（21 条；「X」「甲.md」是文稿名）。旁白、设置页说明里原来就没有「改动」。改完把 `App/Sources`、`Packages/MarkdownCore/Sources` 里的字符串字面量逐个扫过（分得开字符串和注释，插值里的字符串也算），不再有「改动」。规则记在 `docs/decisions.md` ADR-007 末尾「2026-12-17 补：界面文字里的「改动」换成「更改」」。

        | 在哪 | 原文 | 新文 |
        | --- | --- | --- |
        | 横幅标题：iCloud 用不了时锁住的（`DocumentTabView`） | iCloud用不了，改动存不回去 | iCloud用不了，更改存不回去 |
        | 补救框按钮（`WorkspaceShell`） | 放弃改动 | 放弃更改 |
        | 补救框标题：存不进 | 改动存不进“X” | 更改存不进“X” |
        | 补救框标题：iCloud 用不了 | iCloud用不了，改动存不进“X” | iCloud用不了，更改存不进“X” |
        | 补救框说明：存不进 | 原文件可能暂时用不了，或者没有写入权限。可以把这次的改动另存一份放进“外部文稿”再离开。 | 原文件可能暂时用不了，或者没有写入权限。可以把这次的更改另存一份放进“外部文稿”再离开。 |
        | 补救框说明：有冲突，本机有改动 | 冲突还没处理，这次的改动存不进原文件。可以把改动另存一份放进“外部文稿”再离开，也可以取消，留在这里处理冲突。 | 冲突还没处理，这次的更改存不进原文件。可以把更改另存一份放进“外部文稿”再离开，也可以取消，留在这里处理冲突。 |
        | 补救框说明：有冲突，本机没有改动 | 冲突还没处理。本机没有未保存的改动，可以先离开，各个版本都留在磁盘上，下次打开时再处理；也可以取消，留在这里处理冲突。 | 冲突还没处理。本机没有未保存的更改，可以先离开，各个版本都留在磁盘上，下次打开时再处理；也可以取消，留在这里处理冲突。 |
        | 补救框说明：原件已在别处被删 | 原文件已经不在了，这次的改动存不回去。可以把改动另存一份放进“外部文稿”再离开。 | 原文件已经不在了，这次的更改存不回去。可以把更改另存一份放进“外部文稿”再离开。 |
        | 补救框说明：iCloud 用不了 | 这次的改动存不回原文件，iCloud恢复以后也不会再写回去。可以把改动另存一份放进“外部文稿”再离开。 | 这次的更改存不回原文件，iCloud恢复以后也不会再写回去。可以把更改另存一份放进“外部文稿”再离开。 |
        | 有冲突时「重新载入」确认框的说明（`WorkspaceShell`） | 这会切换为磁盘上的版本，当前未保存的改动会自动另存为“冲突副本”。 | 这会切换为磁盘上的版本，当前未保存的更改会自动另存为“冲突副本”。 |
        | 文件操作被挡下：存不进（`DocumentSessionPool`） | “X”有改动存不进原文件，原文件可能暂时用不了，或者没有写入权限。请先处理好这篇文稿里的改动再试。 | “X”有更改存不进原文件，原文件可能暂时用不了，或者没有写入权限。请先处理好这篇文稿里的更改再试。 |
        | 文件操作被挡下：原件已在别处被删 | “X”已在别处被删除，里面还有没存的改动。请先在那一页点“另存副本”或“关闭标签页”，然后再试。 | “X”已在别处被删除，里面还有未保存的更改。请先在那一页点“另存副本”或“关闭标签页”，然后再试。 |
        | 文件操作被挡下：iCloud 用不了时锁住的 | “X”里有iCloud用不了时没存回去的改动，这篇已经不再写回原文件。请先在那一页点“另存副本”或“关闭标签页”，然后再试。 | “X”里有iCloud用不了时未保存的更改，这篇已经不再写回原文件。请先在那一页点“另存副本”或“关闭标签页”，然后再试。 |
        | 换账号的提示标题（`SharedAppStore`） | 没存进去的改动已另存 | 未保存的更改已另存 |
        | 换账号的提示标题：有另存失败的 | 有改动没能保住 | 有更改没能保住 |
        | 换账号的提示说明：另存了的 | “甲.md”“乙.md”里没存进去的改动，已另存一份放进“外部文稿”。 | “甲.md”“乙.md”里未保存的更改已另存一份放进“外部文稿”。 |
        | 换账号的提示说明：没能另存的 | “丙.md”没能另存，没存进去的改动没有保住。 | “丙.md”没能另存，未保存的更改没有保住。 |
        | 补救框点「存一份到斟酌里」，会话已经不在（`WindowModel+Navigation`，标题「无法另存」） | “X”已经关闭，没有可以另存的改动。 | “X”已经关闭，没有可以另存的更改。 |
        | 补救框点「存一份到斟酌里」，另存失败（标题「无法另存」） | 没能把改动存进“外部文稿”，请检查磁盘空间后再试。标签页没有关。 | 没能把更改存进“外部文稿”，请检查磁盘空间后再试。标签页没有关。 |
        | 补救框点「存一份到斟酌里」，另存成功的轻提示 | 改动已另存为“外部文稿”里的“X” | 更改已另存为“外部文稿”里的“X” |
        | 另存的那一份的文件名（`MarkdownCore.BackupFileName.unsavedCopy`） | 原名 (未保存的改动 时间) | 原名 (未保存的更改 时间) |

      - **施工时定的**：
        - **写「未保存的更改」，不是派活时举例的「未存储的更改」**：「没存进去的改动」「没存的改动」「没存回去的改动」和原有的「未保存的改动」都写成「未保存的更改」，一个意思一种说法。Apple 支持网站现在的简体中文使用手册写的是「未保存的更改」（macOS 使用手册）、「保存更改」「放弃更改」（iPhone 使用手册、Apple 邀请），「未存储的更改」只在少数页面上（键盘快捷键、Logic Pro）；斟酌别处一直说「保存」（「自动保存」「无法保存」「保存失败」，冲突副本名里的「本机未保存」），写成「存储」反倒和它们不一致。作者要「存储」的话是一处替换。（2026-12-17 早上作者定：用「保存」，不换成「存储」，见本小节末尾「用词，2026-12-17 早上」那一条。）
        - **另存的副本的文件名也换了**：「原名 (未保存的改动 时间)」是斟酌写出来、用户在文件列表和「更改已另存为……」那句轻提示里看得到的，不换的话一句轻提示里「更改」「改动」两样说法。都是 6 个汉字，字节数不变，按字节截短原名的规则不受影响。以前存下的副本不改名；没有代码按这个名字认文件（只有生成）。这一处在 `MarkdownCore`，包里的测试跟着改。（2026-12-17 早上作者定：保留「(未保存的更改 时间)」，不改。）
        - **句子只顺了一处**：换账号提示的「……里未保存的更改已另存一份放进“外部文稿”。」去掉了逗号（原来主语长才断开）。其余只换词、句子结构不动：「存不进」「存不回去」「用不了」「没能保住」这些留给后面几处。
        - **「放弃更改」**：系统的照片、提醒事项等 App 里同样的按钮就叫「放弃更改」。
        - **代码注释只改引界面原文的五处**：三处「改动存不进」（指补救框：`WorkspaceShell` 里补救框标题的说明、`WindowModel.isSavingBeforeClose`、`WindowModel+Navigation` 关多页前钉住文件面板那一句）、`BackupFileName.unsavedCopy` 说明里的文件名格式、`ICloudUnsavedChangesTests` 找副本的那一句；叙述性的「改动」不改。
        - **文档**：现在界面上还有的、用「」引的原文跟着改了（`docs/decisions.md` 12 处、本计划 20 处、`docs/pitfalls.md` 1 处）。已经被换掉的旧说法照原样留着：第 2 件以前合成的那一句「有改动存不进去……」（decisions.md 4 处，本计划 1A、第 1 件、第 2 件「现状」各 1 处），第 2 件补以前③④两句提示的整句（decisions.md、本计划第 2 件「用词」各 2 处）。不是界面原文的（规则、概念、ADR 标题、计划里施工前写的大意「换账号前没存进去的改动另存到了……」）也不改。本计划第 1 件「改法」里括号中的按钮名（存一份到斟酌里 / 放弃改动 / 取消）没有用「」引，没改。
        - **没换的**：「法律信息」里显示的第三方声明（mhchemParser、New Computer Modern 两段说明里的「没有改动」「改动」，由 `scripts/third-party-licenses/` 下的 `NOTICE.txt` 生成进 `third-party-notices.json`）说的是对第三方文件的修改，不是编辑文稿的更改；要改得改许可证说明、重新生成声明，没动。实验目录已冻结，不改。
      - **测试**：断言写死旧字的跟着改：`ICloudUnsavedChangesTests` 找副本的前缀和换账号提示的标题（等「未保存的更改已另存」），`DocumentSessionTests` 三处副本名前缀，包里 `BackupFileNameTests` 的副本名（另一条拿同样的后缀测截短，跟着换成新后缀）。没有新增用例。补救框、横幅、确认框、轻提示没有模型测试断言整句；`App/UITests` 里没有用到这些字的用例。
      - **在改之前的实现上**（七个源文件换回改之前的样子、只留改过的测试，跑完逐字节换回）：包里 `BackupFileNameTests` 16 条里 1 条失败（副本名）；App 侧跑 `DocumentSessionTests`、`ICloudUnsavedChangesTests`、`BlockedFileOperationTests` 58 条，8 条失败（15 处）：按新名字找不到副本 13 处（`DocumentSessionTests` 2 条、`ICloudUnsavedChangesTests` 6 条），换账号提示的标题等不到 1 处、随之抛出的等待超时 1 处。`BlockedFileOperationTests` 的断言只看「存不进原文件」「冲突还没处理」「另存副本」这些没变的字，照旧通过。
      - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MarkdownCore` 298/298，零警告；`MDMdEModelTests` 261/261（跑一遍）；换回新实现、重新增量构建以后，上面三个类 58/58。增量构建（含 UI 测试目标；改过的七个源文件、两个测试文件都重新编译了）零警告。`App/UITests` 里没有用到改过的文字的用例，没有跑界面测试。`verify.mjs`、语言服务的测试没有重跑（没改 `src/`）。
      - **没验证的**：界面上一处都没有看过：补救框、横幅、换账号提示、被挡下的提示在模拟器上要造出冲突、存不进、原件被删或 iCloud 用不了才弹得出来，iCloud 那几种模拟器上走不到。截图和用词待作者早上定。真机未验证。
    - **3E-6 新加的提示按 Apple 口吻改写，「用不了」改「不可用」，灰色收藏不另画图标（用词和样子，2026-12-17）**：
      - **作者定的**（2026-12-17）：3E-6 新加、改过的界面文字一律按 Apple 系统 App 的口吻改写，句子短，用「无法」「尚未」「已被移动或删除」「不可用」这类说法；界面上的「用不了」全 App 统一成「不可用」（含旁白）。第 1 件横幅标题以「iCloud不可用」开头，补救框（iCloud 不可用的那一种）和横幅上的「另存副本」「关闭标签页」协调，换 Apple 账号的提示说明改用 1C 的说法「检测到Apple账号已切换，…」；第 2 件被挡下的说明尽量短，③④说出「另存副本」「关闭标签页」两个按钮名；第 4 件三句轻提示逐字用作者定稿的，旁白里的原因跟着改；第 4 件灰色收藏不另画图标（找不到的、iCloud 不可用的都按是不是文件夹画正常图标），星标照旧跟着变灰；第 5 件提示框按钮短一些，说明别在第三行剩孤字。「更改」沿用上一条。截图和用词待作者早上定。
      - **做了什么**：八个源文件里的界面文字按下表改了（「X」「甲.md」是文稿名），另有两个源文件只改了引按钮名的注释。补救框上另存一份的那个按钮按原因给名字（新加的 `WorkspaceShell.unsavedCloseKeepCopyTitle`）：iCloud 不可用那一种叫「另存副本」，别的三种照 1B。起始页收藏的图标去掉 `StartPageView.favoriteIconName`，照 3E-6 以前按是不是文件夹画（`folder.fill` / `doc.text`），灰色、星标、旁白的写法没动。改完把 `App/Sources`、`Packages/MarkdownCore/Sources` 里的字符串字面量逐个扫过（分得开字符串和注释，插值里的字符串也算），不再有「用不了」。规则记在 `docs/decisions.md` ADR-007 末尾「2026-12-17 补：3E-6 新加的提示按 Apple 系统 App 的口吻改写，「用不了」统一成「不可用」，灰色收藏不另画图标」。

        | 在哪 | 原文 | 新文 |
        | --- | --- | --- |
        | 第 1 件 横幅标题：iCloud 不可用时锁住的（`DocumentTabView`） | iCloud用不了，更改存不回去 | iCloud不可用，无法保存更改 |
        | 第 1 件 横幅说明 | 自动保存已暂停，iCloud恢复以后这篇也不会再写回原文件。可以另存一份副本，或直接关闭标签页。 | 自动保存已暂停。即使iCloud恢复，更改也不会写回原文件。可以另存副本，或关闭标签页。 |
        | 第 1 件 补救框标题：iCloud 不可用（`WorkspaceShell`） | iCloud用不了，更改存不进“X” | iCloud不可用，无法保存“X” |
        | 第 1 件 补救框说明：iCloud 不可用 | 这次的更改存不回原文件，iCloud恢复以后也不会再写回去。可以把更改另存一份放进“外部文稿”再离开。 | 即使iCloud恢复，更改也不会写回原文件。可以将副本另存到“外部文稿”。 |
        | 第 1 件 补救框按钮：只改 iCloud 不可用那一种（存不进、有冲突、原件已删照旧） | 存一份到斟酌里 | 另存副本 |
        | 1B 补救框说明：存不进（3E-6 以前就有，只换「用不了」） | 原文件可能暂时用不了，或者没有写入权限。可以把这次的更改另存一份放进“外部文稿”再离开。 | 原文件可能暂时不可用，或者没有写入权限。可以把这次的更改另存一份放进“外部文稿”再离开。 |
        | 第 1 件 换账号的提示标题（`SharedAppStore`） | 未保存的更改已另存 | 已另存未保存的更改 |
        | 第 1 件 换账号的提示标题：有另存失败的 | 有更改没能保住 | 某些更改已丢失 |
        | 第 1 件 换账号的提示说明：开头 | 检测到Apple账号有变化，原账号iCloud里的文稿都已关闭。 | 检测到Apple账号已切换，原账号iCloud中的文稿已关闭。 |
        | 第 1 件 换账号的提示说明：另存了的 | “甲.md”“乙.md”里未保存的更改已另存一份放进“外部文稿”。 | “甲.md”“乙.md”的更改已另存到“外部文稿”。 |
        | 第 1 件 换账号的提示说明：没能另存的 | “丙.md”没能另存，未保存的更改没有保住。 | “丙.md”的更改无法另存，已丢失。 |
        | 第 2 件 被挡下①：存不进（`DocumentSessionPool`） | “X”有更改存不进原文件，原文件可能暂时用不了，或者没有写入权限。请先处理好这篇文稿里的更改再试。 | “X”中有无法保存的更改，原文件可能暂时不可用或没有写入权限。请打开文稿处理这些更改。 |
        | 第 2 件 被挡下②：有冲突 | “X”在别处被修改了，冲突还没处理。请先处理好冲突再试。 | “X”已在别处被修改，冲突尚未解决。请打开文稿解决冲突。 |
        | 第 2 件 被挡下③：原件已在别处被删 | “X”已在别处被删除，里面还有未保存的更改。请先在那一页点“另存副本”或“关闭标签页”，然后再试。 | “X”已在别处被删除，但仍有未保存的更改。请打开文稿，轻点“另存副本”或“关闭标签页”。 |
        | 第 2 件 被挡下④：iCloud 不可用时锁住的 | “X”里有iCloud用不了时未保存的更改，这篇已经不再写回原文件。请先在那一页点“另存副本”或“关闭标签页”，然后再试。 | “X”中有iCloud不可用时未保存的更改。请打开文稿，轻点“另存副本”或“关闭标签页”。 |
        | 第 2 件 提示框按钮（主界面 `WorkspaceShell`、设置页 `SheetsView`） | 打开这篇文稿 | 打开文稿 |
        | 第 2 件 点「打开文稿」时找不到的轻提示（`WindowModel+Navigation`） | 找不到文稿“X” | 找不到“X”。它可能已被移动或删除。 |
        | 第 4 件 收藏的轻提示：iCloud 里找不到（`WindowModel`） | 找不到“X”，可能还没从iCloud同步下来，也可能已在别处删除。 | 找不到“X”。它可能尚未从iCloud同步，或已被删除。 |
        | 第 4 件 收藏的轻提示：本地找不到 | 找不到“X”，可能已在别处删除或移走。 | 找不到“X”。它可能已被移动或删除。 |
        | 第 4 件 收藏的轻提示：iCloud 不可用 | iCloud用不了，打不开“X”。 | iCloud不可用，无法打开“X”。 |
        | 第 4 件 收藏的旁白：iCloud 不可用（`StartPageView`） | iCloud用不了 | iCloud不可用 |
        | 第 4 件 灰色收藏的图标（样子，`StartPageView`） | 找不到的画虚线框里的问号（`questionmark.square.dashed`），iCloud 不可用的画带斜杠的云（`icloud.slash`） | 不另画，和找得到的一样按是不是文件夹画（`folder.fill` / `doc.text`）；灰着的都不在文件索引里，实际都画 `doc.text` |
        | 第 5 件 提示框标题（`SheetsView`） | iCloud云盘里还没有“斟酌笔记” | iCloud云盘中尚无“斟酌笔记” |
        | 第 5 件 提示框说明 | 在别的设备上用过斟酌的话，等那边的文稿同步过来就行；第一次用就新建一个。 | 如果在其他设备上使用过斟酌，可等待文稿同步；首次使用可新建此文件夹。 |
        | 第 5 件 提示框按钮 | 等云端同步过来 | 等待同步 |

        没改的：横幅按钮「另存副本」「关闭标签页」，补救框的「放弃更改」「取消」，被挡下提示框的「好」和标题（「删除失败」等操作名），收藏的旁白「找不到」，连接中的轻提示「正在连接iCloud，请稍候…」（3E-6 以前就有，第 4 件只是挪了地方），第 5 件的「新建“斟酌笔记”」「取消」，第 6 件的「斟酌无法记住“X”的位置。」（施工时已经是这个口吻，截图里长名字折两行、不剩孤字）。
      - **施工时定的**：
        - **「保存」不写「存储」**：系统 App 里 Save 多译成「存储」，斟酌别处一直说「保存」，上一条也定了「未保存的更改」，照旧。要用户点界面上的按钮时说「轻点“…”」：iOS 的说法，斟酌设置页的说明原来就这样说（「轻点返回或前进按钮…」）。（2026-12-17 早上作者定：用「保存」。）
        - **被挡下的四种说明都以「请打开文稿…」收尾**：和提示框上的按钮对上，看了就知道下一步按哪个；不再说「然后再试」，标题就是「删除失败」这样的操作名，处理完再试不用说。①的原因（原文件可能暂时不可用或没有写入权限）留着：用户要靠它判断是等一等还是去改权限。④不再说「这篇已经不再写回原文件」：为什么 iCloud 恢复以后还挡着，那一页的横幅上写着；仍是过去的说法（「iCloud不可用时未保存的更改」），iCloud 恢复以后这句话照样对（第 2 件的理由）。
        - **折行估算**：没有截图，按 iPhone 13 mini 上提示框的文字区约 260pt、说明 15pt、标题 17pt 半粗，用 CoreText 排了一遍（引号按全角、汉字和西文之间加四分之一空格；拿第 5 件、第 6 件旧截图的折行对过，每行的字数对得上）。文稿名长一点（「年度计划.md」）时，原来①③④折 4 行（①③末行只剩「试。」），现在①③④3 行、②照旧 2 行；第 5 件的说明 34 个字，正好两行、每行 17 个字，不再剩「一个。」；横幅说明（约 288pt、13pt）原来 3 行、末行剩「页。」，现在 2 行。iOS 还会把末行只剩一个字的往下多挤一个字（第 5 件旧截图里的「一个。」就是这样来的），估算里没算，实际以截图为准。
        - **补救框上另存一份的按钮只改 iCloud 不可用那一种**：作者点名的是这一种，和横幅上的「另存副本」同名，说明的后半句说副本放在哪（按钮上没说）；在补救框里点它是另存以后离开（照旧）。存不进、有冲突、原件已删三种是 1B 的，按钮照旧叫「存一份到斟酌里」、说明照旧（存不进那一句只换了「用不了」）。原件已删那一种和 iCloud 这一种共用一个横幅，按钮名却不一样，要不要统一待作者定。（2026-12-17 早上作者定：四种都叫「另存副本」，见下一条。）
        - **横幅和补救框用同一句「即使iCloud恢复，更改也不会写回原文件。」**：一件事一个说法。横幅标题「iCloud不可用，无法保存更改」用的是作者举例里的「无法」，没用「存回」；补救框标题照它写成「iCloud不可用，无法保存“X”」。iCloud 恢复以后横幅、补救框照旧说「iCloud不可用」（断开是永久的），作者定了横幅以它开头，补救框跟着。（2026-12-17 早上作者改：只在 App 此刻 iCloud 不可用时带，恢复以后去掉，见下一条。）
        - **换账号的提示**：说明照 1C 以「检测到Apple账号已切换，」开头；标题已经说了「未保存的更改」，说明里去掉这几个字，短一些；另存失败的那一种标题照实说后果「某些更改已丢失」（Apple 的说法是「更改将会丢失」），全都没能另存时「某些」也说得通，没有另分第三种标题。（2026-12-17 早上作者改成「无法另存全部更改」，见下一条。）
        - **「打开这篇文稿」改叫「打开文稿」**：系统提示框的按钮多是动词加名词，不带「这篇」，说明里已经写着是哪一篇。代码注释里用「」引它的跟着改了（App 里 6 个文件，4 个源文件、2 个测试文件；包里 2 处）；文档里记施工经过的「打开这篇文稿」照原样留着（ADR、本计划的小节标题和施工记录都按它称呼这个功能，ADR 那一条补记加了一句「2026-12-17 改叫「打开文稿」」）。点它时找不到的轻提示和第 4 件本地找不到的那一句一样：同样是「找不到这一篇」，一个说法。
        - **第 5 件**：标题「尚无」是系统空状态的说法（「尚无项目」），比「没有」多一层「还没同步过来」的意思；按钮「等待同步」照旧直接写会发生的事（作者 2026-12-16 定的问法），4 个字。
        - **灰色收藏的图标**：灰着的都不在文件索引里（`FavoriteStatus.evaluate` 先看找不找得到，找得到的不会灰），`isFolder` 一定是 false，所以找不到的文件夹收藏、iCloud 不可用时的 iCloud 文件夹收藏画的是文稿的图标（和 iCloud 连接中时一样，原来就这样）。不按名字有没有扩展名去猜（第 4 件的理由）。图标、名称、星标照旧是次要颜色。
        - **代码注释只改引界面原文的**：引「打开这篇文稿」的那些、`ICloudUnsavedChangesTests` 里补救框那一步的注释、测试里引「等云端同步过来」的三处注释和一处断言说明；叙述性的「iCloud 用不了」（规则、概念）不改。
        - **文档**：说现在界面上是什么样的地方跟着改了（本计划第六节 3E-6 那几条，ADR 里的旁白、iCloud 恢复以后的横幅；本计划第 1 件「读代码看到、没有改的」里横幅那一句加了注）；记施工经过的用词草稿照原样留着，各加了一句指到这里（本计划第 1、2、4、5 件和第 2 件补；ADR 对应的几条补记，第 4 件的图标那一条在 ADR 里划掉）；上一条的「原文 → 新文」表照原样留着。
      - **测试**：断言写死旧字的跟着改：`BlockedFileOperationTests` 6 处（有冲突的说「冲突尚未解决」、两处「不说无法保存」，存不进的说「无法保存的更改」，别的入口说「“外.md”已在别处被修改」，找不到的轻提示整句），`ICloudUnsavedChangesTests` 4 处（两处说明里有「iCloud不可用」，换账号的标题「已另存未保存的更改」，另存失败的说「无法另存」），`FavoriteKeepingTests` 3 处（三句轻提示整句）；`ICloudSyncTests`、`SharedAppStoreCloudStateTests` 只改了注释和一处断言说明。没有新增用例。横幅、补救框、「斟酌笔记」提示框、旁白、图标没有模型测试断言（换账号的提示只断言标题和说明里的几个字）；`App/UITests` 里没有用到改过的文字的用例（逐个找过）。
      - **在改之前的实现上**（十个源文件换回改之前的样子、只留改过的测试，跑完逐字节换回）：跑改过的五个测试类 78 条，9 条失败（18 处）：`BlockedFileOperationTests` 3 条 10 处（冲突、存不进的说明各 1 处，别的入口 7 处，找不到的轻提示 1 处），`FavoriteKeepingTests` 2 条 3 处（三句轻提示），`ICloudUnsavedChangesTests` 4 条 5 处（两条的说明里没有「iCloud不可用」，另存失败的没有「无法另存」，换账号的新标题等不到、随之等待超时和抛出各 1 处）。两处「不说无法保存」的断言在旧实现上照样通过（旧说明里本来就没有这几个字）。改的是用词，没有另做逐处改坏的反向核对：上面旧实现上的这一轮就是拿旧字跑新断言。
      - **验证**：（iOS 27.3 模拟器，iPhone 13 mini）`MDMdEModelTests` 261/261（跑一遍）；换回新实现、重新增量构建以后，上面五个类 78/78。`MarkdownCore` 298/298（包里只改了两处注释），零警告。增量构建（含 UI 测试目标；改过的十个源文件、五个测试文件都重新编译了）零警告。`App/UITests` 里没有用到改过的文字的用例，没有跑界面测试。`verify.mjs`、语言服务的测试没有重跑（没改 `src/`）。
      - **没验证的**：界面上一处都没有看过，这一步没有截图（截图和用词待作者早上定）。折行是估算的，iOS 实际怎么折没有看。横幅、补救框、换账号提示、被挡下的四种提示、「斟酌笔记」提示框在模拟器上要造出 iCloud 不可用、冲突、存不进、原件被删，或者临时改代码才弹得出来；灰色收藏的图标要有找不到的收藏（在「文件」App 里删掉收藏的文稿就有）。真机未验证。
    - **补救框的按钮都叫「另存副本」，旧提示按 Apple 口吻改写，iCloud 恢复以后标题去掉「iCloud不可用，」（用词，2026-12-17 早上，`96fab1c`）**：
      - **作者定的**（2026-12-17 早上，看过问题清单以后）：
        - 「保存」还是「存储」：用「保存」，不换成「存储」（「存储位置」这类说存放地方的不算）。不用改代码：界面字符串里本来就没有拿「存储」表示保存的，只有设置页说明里说存放地方的「存储位置前缀」。
        - 关标签页、切走文稿时的补救框：另存一份的按钮四种原因（存不进、有冲突且有更改、原件已删、iCloud不可用）一律叫「另存副本」，不再有「存一份到斟酌里」；存不进、有冲突（有更改、没有更改两种）、原件已删的标题和说明照作者拟好的文字逐字改，没有更改的冲突那个按钮「以后再处理」改叫「稍后解决」；iCloud 不可用的说明、「放弃更改」「取消」不变。
        - 文稿页横幅：「已在别处被删除」的说明、冲突横幅的标题照拟好的文字改，别的不变；冲突时「重新载入」的确认框不改。
        - 换 Apple 账号、有文稿没能另存时的提示标题：「某些更改已丢失」→「无法另存全部更改」；全部另存成功时的「已另存未保存的更改」和说明不变。
        - iCloud 恢复以后：因 iCloud 不可用和原件断开的文稿，断开是永久的，恢复以后也不写回。只有 App 此刻的 iCloud 可用状态是不可用（`ICloudAvailabilityState.unavailable(_)`）时，标题才带「iCloud不可用，」（横幅「iCloud不可用，无法保存更改」、补救框「iCloud不可用，无法保存“X”」）；别的状态一律去掉前半句（横幅「无法保存更改」、补救框「无法保存“X”」）。说明都不变。状态变了标题跟着变（横幅开着时 iCloud 恢复，标题随之更新）。
        - 副本文件名保留「(未保存的更改 时间)」，不改。不用改代码。
      - **做了什么**：补救框「原因 →（标题、说明、另存按钮、离开按钮）」和横幅的标题、说明收进新文件 `App/Sources/Model/UnsavedChangesWording.swift`：`UnsavedCloseWording`（`init(request:iCloudState:)`；请求为 nil 是补救框收起的那一下，标题空着，说明和按钮照存不进的那一种，和原来一样）、`DocumentBannerWording`（`detached(_:iCloudState:)`、`externalConflict`），iCloud 状态那条规则是 `ICloudAvailabilityState.lockedDocumentTitlePrefix`（只有 `.unavailable` 给「iCloud不可用，」）。`WorkspaceShell` 的补救框、`DocumentTabView` 的三种横幅只取用（删掉 `unsavedCloseTitle`、`unsavedCloseKeepCopyTitle`、`unsavedCloseMessage`；另存按钮有才画，离开按钮按会不会丢更改画不画成破坏性的，按钮的顺序和点了做的事没变）；断开的横幅读 `model.iCloudState`（即 `WorkspaceStore.iCloudState`，被观察的属性），iCloud 状态一变跟着重画。换账号的标题在 `SharedAppStore.accountChangeCopyNotice`。界面文字按下表改了（「X」是文稿名）：

        | 在哪 | 原文 | 新文 |
        | --- | --- | --- |
        | 补救框按钮：另存一份（存不进、有冲突且有更改、原件已删三种；iCloud 不可用那一种原来就是这个名字） | 存一份到斟酌里 | 另存副本 |
        | 补救框标题：存不进（原在 `WorkspaceShell`，现在 `UnsavedCloseWording`） | 更改存不进“X” | 无法保存“X” |
        | 补救框说明：存不进 | 原文件可能暂时不可用，或者没有写入权限。可以把这次的更改另存一份放进“外部文稿”再离开。 | 原文件可能暂时不可用，或没有写入权限。可以将副本另存到“外部文稿”。 |
        | 补救框标题：有冲突（有没有更改都是这一句） | “X”在别处被修改了 | “X”已在别处被修改 |
        | 补救框说明：有冲突，有更改 | 冲突还没处理，这次的更改存不进原文件。可以把更改另存一份放进“外部文稿”再离开，也可以取消，留在这里处理冲突。 | 冲突尚未解决，无法保存更改。可以将副本另存到“外部文稿”，或取消后解决冲突。 |
        | 补救框说明：有冲突，没有更改 | 冲突还没处理。本机没有未保存的更改，可以先离开，各个版本都留在磁盘上，下次打开时再处理；也可以取消，留在这里处理冲突。 | 冲突尚未解决。此设备上没有未保存的更改，各个版本都会保留，可以下次打开时再解决。 |
        | 补救框按钮：有冲突，没有更改 | 以后再处理 | 稍后解决 |
        | 补救框说明：原件已删 | 原文件已经不在了，这次的更改存不回去。可以把更改另存一份放进“外部文稿”再离开。 | 更改无法写回已删除的原文件。可以将副本另存到“外部文稿”。 |
        | 补救框标题：iCloud 不可用时锁住的 | 一律「iCloud不可用，无法保存“X”」 | App 此刻 iCloud 不可用时照旧；别的状态「无法保存“X”」 |
        | 横幅说明：已在别处被删除（原在 `DocumentTabView`，现在 `DocumentBannerWording`） | 自动保存已暂停，不会把已删除的文件重新写回磁盘。可以另存一份副本，或直接关闭标签页。 | 自动保存已暂停，更改不会写回已删除的文件。可以另存副本，或关闭标签页。 |
        | 横幅标题：冲突 | 这篇文稿在别处被修改了 | 这篇文稿已在别处被修改 |
        | 横幅标题：iCloud 不可用时锁住的 | 一律「iCloud不可用，无法保存更改」 | App 此刻 iCloud 不可用时照旧；别的状态「无法保存更改」 |
        | 换账号的提示标题：有没能另存的（`SharedAppStore`） | 某些更改已丢失 | 无法另存全部更改 |

        没改的：补救框原件已删的标题「“X”已在别处被删除」、iCloud 不可用的说明、「放弃更改」「取消」；横幅已删除的标题，冲突、iCloud 不可用的说明，「另存副本」「关闭标签页」等按钮；换账号全部另存成功时的标题「已另存未保存的更改」和说明；「重新载入磁盘版本？」确认框；副本文件名。

        App 的 iCloud 状态（`ICloudAvailabilityState` 五种，括号里是设置页「状态」一栏的叫法）各显示哪种：`.unavailable(.notSignedIn)`（未开启：没登录 Apple 账号，或系统设置里没给斟酌开 iCloud 云盘）带「iCloud不可用，」；`.unavailable(.containerUnavailable)`（不可用：容器接不上，或当前构建没有 iCloud 权限）带；`.loading`（正在连接…：冷启动、重新连接、回到前台时重新探一次容器的那一小段）不带；`.available`（已开启）不带；`.disabledByUser`（已关闭：在斟酌设置里关了「使用iCloud云盘」，或首次启动探测到容器里没有文稿）不带。没有单独的「检查中」状态，回到前台重新探容器走的就是 `.loading`。
      - **施工时定的**：
        - **取字放在 App 的模型层，单独一个文件**：要按的是 `PendingUnsavedClose.Reason`、`DocumentSession.Detachment`、`ICloudAvailabilityState` 三个 App 里的类型，放进 `MarkdownCore` 得在包里另起一套同样的枚举，没有别的逻辑；放在模型层，`MDMdEModelTests` 能直接逐字钉住，界面只取用。没放进补救框请求所在的 `AppModelTypes.swift`：一个文件管这几处文字，文件头写明另外两处（换账号的提示在 `SharedAppStore.accountChangeCopyNotice`，文件操作被挡下的说明在 `FileOperationBlocked`）在哪。
        - **「App 此刻的 iCloud 状态」用 `WindowModel.iCloudState`**（即 `WorkspaceStore.iCloudState`，设置页「状态」一栏显示的也是它），不用 `ICloudSyncService.state`：界面别处都读这一份，它是被观察的，横幅读它才会跟着重画。读代码看的：锁住和换状态在同一段主线程代码里（`handleICloudStateChange` 先锁再 `updateICloudState`，状态在第一次让出之前就换了），横幅第一次画出来就是新状态。
        - **「稍后解决」照原来「以后再处理」的样子**：不画成破坏性的，点了做的事不变（离开，冲突留到下次打开）。
        - **补救框上的「另存副本」照旧是另存以后离开**：和横幅上点（另存、留在原页）做的事不完全一样，现在同名。
        - **测试怎么钉**：取字逐字钉在新的 `UnsavedChangesWordingTests`；「横幅开着时 iCloud 恢复，标题随之更新」放在 `ICloudUnsavedChangesTests`，照横幅的做法盯着（读到的被观察属性一变就再取一遍标题，和 `FavoriteKeepingTests` 里盯起始页的写法一样），没有给正式代码加测试用的钩子。
        - **注释**：引界面原文的跟着改（「存一份到斟酌里」在 `DocumentSession` 和 `ICloudUnsavedChangesTests` 两处，「更改存不进」在 `WindowModel`、`WindowModel+Navigation`）；叙述性的「存不进」「改动」不改。
        - **文档**：本小节前面几条里被这一条改掉的说法照原样留着，各加了一句指到这里（第 1 件的用词和「读代码看到、没有改的」，「改动」换「更改」那一条的「存储」和副本文件名，上一条的「保存」、另存按钮、iCloud 恢复以后的标题、换账号失败的标题）；前面几处写「见本小节末尾「作者看过以后定的」最后一条」的，改成指名「新加的提示按 Apple 口吻改写」那一条（这一条加在它后面）。第六节第 1 件两条按新的标题改写，3E-6 末尾补一条用词的真机项。`docs/decisions.md` 这一步没有改（这一步只改计划）：ADR-007 里引旧说法的几处（补救框的「存一份到斟酌里」、iCloud 恢复以后的横幅、换账号失败的标题）和这次的用词规则，等之后补。
      - **用例**（`UnsavedChangesWordingTests` 新增 10 条；`ICloudUnsavedChangesTests` 新增 1 条、改 1 条）：
        - `UnsavedChangesWordingTests`：补救框五条（存不进、有冲突有更改、有冲突没有更改、原件已删、iCloud 不可用：标题、说明、两个按钮、离开会不会丢更改整句比；前四种在五个 iCloud 状态下取出来都一样，iCloud 不可用那一种标题逐个状态看）；补救框收起的那一下；横幅三条（已删除；iCloud 不可用，标题逐个状态看；冲突）；换账号的提示（全都另存了、有没能另存的、全都没能另存，标题和说明整句）。
        - `testLockedDocumentTitlesFollowTheCurrentICloudState`：iCloud 不可用时锁住一篇，照横幅的做法盯着标题；iCloud 恢复以后这一篇照旧锁着，横幅重画、标题变成「无法保存更改」，横幅一直在；这时关标签页，补救框标题「无法保存“甲.md”」，取消，留在原页；又不可用了，标题再带上。
        - `testAccountChangeNamesDocumentsWhoseCopyFailed` 加一句标题是「无法另存全部更改」。
      - **在改之前的实现上**（先把旧的取字原样搬进新文件、界面改成取用它，文字和规则一个字没动，在这一版上跑这两个类，然后才改文字）：20 条里 12 条失败，28 处。`UnsavedChangesWordingTests` 10 条全部失败，25 处：存不进 3 处（标题、说明、另存按钮是「存一份到斟酌里」），有冲突有更改 3 处（标题「在别处被修改了」、说明、另存按钮），有冲突没有更改 3 处（标题、说明、离开按钮「以后再处理」），原件已删 2 处（说明、另存按钮），iCloud 不可用 3 处（连接中、已接好、关了 iCloud 云盘三种状态下标题仍带「iCloud不可用，」），收起的那一下 4 处（两种状态下的说明、另存按钮），横幅已删除 1 处（说明），横幅 iCloud 不可用 3 处（同上三种状态），横幅冲突 1 处（标题），换账号 2 处（有没能另存的、全都没能另存的标题是「某些更改已丢失」）。`ICloudUnsavedChangesTests` 2 条失败，3 处：新增那条 2 处（iCloud 恢复以后横幅重画了两次，连接中、已接好各一次，读到的仍是「iCloud不可用，无法保存更改」；补救框的标题仍带前半句），另存失败那条 1 处（标题「某些更改已丢失」）；原来的 8 条通过。改的是用词，没有另做逐处改坏的反向核对。
      - **验证**：（iOS 27.3 模拟器，iPhone 13 mini 3E-6-早上）`MDMdEModelTests` 272/272（261 条加 11 条）；改过的两个类（20 条）`-test-iterations 3` 共 60 次全过。`MarkdownCore` 298/298，零警告（包没改）。Debug build-for-testing 在新的构建目录里从头构建（旧实现那一版、最后的代码各一次），零警告（日志里唯一一行带 warning 的是 `appintentsmetadataprocessor` 自己的提示）。`App/UITests` 里没有用到改过的文字的用例，没有跑界面测试。`verify.mjs`、语言服务的测试没有重跑（没改 `src/`）。改完把 `App/Sources`、`Packages/MarkdownCore/Sources` 里的字符串字面量逐个扫过（分得开字符串和注释，插值里的字符串也算）：不再有「存一份到斟酌里」「存不进」「存不回去」「以后再处理」「在别处被修改了」「某些更改已丢失」，别的「存不…」「存一份」也没有了；「存储」只有设置页说明里的「存储位置前缀」和一句开发用的断言。旁白、轻提示、别的提示里没有引这些说法的（横幅、补救框的旁白读的就是上面的字）。
      - **没验证的**：界面上一处都没有看过（**未验证，待截图**）：补救框四种（加没有更改的冲突）、三种横幅、换账号提示的折行和样子；横幅开着时 iCloud 恢复、标题跟着变，只有模型测试；补救框开着时 iCloud 状态变了，弹着的框标题跟不跟着换没有看（SwiftUI 弹框开着时换标题，没有查过）。真机未验证，要看的记在第六节。
      - **读代码看到、没有改的**（**未验证**）：
        - iCloud 仍不可用时，App 每次回到前台（`handleAppDidBecomeActive` → `ICloudSyncService.resumeMonitoring` → `refreshContainer`）都重新探一次容器，状态先变成连接中再落定成不可用；按定的规则，这一小段横幅标题去掉「iCloud不可用，」，落定以后再带上，会闪一下。用例里盯到的标题依次是「iCloud不可用，无法保存更改」→「无法保存更改」（连接中）→「无法保存更改」（已接好）→「无法保存更改」（连接中）→「iCloud不可用，无法保存更改」。要不要连接中也带前半句，待作者定。
        - 关了 iCloud 云盘（`.disabledByUser`）、没登录（`.notSignedIn`）时还开着锁住的横幅，正常碰不上：关之前要先关掉 iCloud 文稿，锁住的还有没留下的更改就挡着关不掉；退出 Apple 账号先走换账号那条路，锁住的都另存或放弃了。
        - 界面上别处口语的「存进」「存坏」没改：附件存不下时的轻提示「无法存进附件文件夹，请检查它的权限和磁盘空间。」，补救框点「另存副本」另存失败的「没能把更改存进“外部文稿”，请检查磁盘空间后再试。标签页没有关。」，横幅点「另存副本」另存失败的「没能把文稿另存进“外部文稿”，请检查磁盘空间后再试。」，非 UTF-8 横幅的「直接编辑可能把它存坏。」。
        - 补救框点「另存副本」成功的轻提示「更改已另存为“外部文稿”里的“X”」和横幅上点的「已另存为“外部文稿”里的“X”」不一样，没有统一。
    - **挂整个「我的iPhone」时那一行叫「我的iPhone」（外部文件夹，2026-12-17 早上，`2192aaa`）**：
      - **作者定的**（2026-12-17 早上，看过问题清单以后；阶段 5「已知观察项」外部文件夹那一条）：用「打开文件夹…」挂整个「我的iPhone」时，文件面板里那一行叫「我的iPhone」，iPad 上叫「我的iPad」，和「文件」App 一致，不再叫「本地文件」。外部文件夹别的都照现状：别的 App 的文件夹仍显示「Documents」（不做改名，挂上时不问名字）；挂整个「我的iPhone」时不加一次性提示；「在“文件”中显示」用的 `shareddocuments://` 留着（单独问的，作者答「留着」）。
      - **做了什么**：名字的取法从 `ExternalFolderMounts.friendlyFolderName` 挪进 `MarkdownCore.ExternalFolderNaming`（新文件）：系统给的显示名（`localizedName`）有、又不全是空白就看它，否则看目录名；是「File Provider Storage」叫「我的」加设备名（原来「本地文件」），「com~apple~CloudDocs」叫「iCloud云盘」，都没有叫「外部文件夹」，别的照原名。「我的」加设备名只在 `WorkspaceDisplayScope.sectionTitle` 拼一处（新加，「本地工作区」「iCloud工作区」「我的iPhone」三节的标题一起挪进包里），App 的 `WorkspaceSection.sectionTitle` 转给它；`ExternalFolderMounts` 建的时候从 `WorkspaceStore.localDevicePrefix`（`UIDevice.current.model`，测试里注入）拿设备名，只在挂上、重新选（`mount`）时取名字。已经挂上的不改名：读代码确认过，挂载表存的是挂上时取的名字（`SavedBookmark.displayName`），重新解析（`reload`：启动时、每次挂载和移除以后整张表重来）照存下来的用；这个名字是逻辑路径 `Device:<名字>/…` 的第一段，标签页、收藏、最近打开都记着它。没改，加用例钉住。地址栏的前缀、重名的去重没改，加用例钉住。`docs/pitfalls.md`「剪贴板、拖放与文件」那两条、`docs/decisions.md` ADR-007 上一条补记按新名字改写，ADR-007 末尾补「2026-12-17 补：挂整个「我的iPhone」时那一行叫「我的iPhone」，外部文件夹别的照现状」（随实现提交）。界面文字（新挂的那一行；已经挂着的都不变）：

        | 在哪 | 原文 | 新文 |
        | --- | --- | --- |
        | 文件面板里挂整个「我的iPhone」的那一行 | 本地文件 | 我的iPhone（iPad 上 我的iPad） |
        | 地址栏、副标题、搜索结果、拷贝路径（绝对路径） | iPhone/本地文件/… | iPhone/我的iPhone/…（iPad 上 iPad/我的iPad/…） |
        | 移除的确认框 | 从列表中移除“本地文件”？ | 从列表中移除“我的iPhone”？ |
        | 做不出书签时（3E-6 第 6 件） | 斟酌无法记住“本地文件”的位置。 | 斟酌无法记住“我的iPhone”的位置。 |

        文件面板的节标题「本地工作区」「iCloud工作区」「我的iPhone」「我的iPad」一个字没变，只是挪了拼的地方。
      - **施工时定的**：
        - **取名放进 `MarkdownCore`**：只看两个名字和设备名，是纯逻辑（AGENTS.md 第 1 条）；读资源值（`localizedName`）留在 App 的 `ExternalFolderMounts.displayName(for:)`。
        - **「我的」加设备名放在 `WorkspaceDisplayScope.sectionTitle`**：节标题原来在 App 的 `WorkspaceSection` 里，这一行的名字在包里，要共用一处只能把节标题挪进包。三节的标题一起挪，免得一半在包里一半在 App 里；`WorkspaceSection.sectionTitle` 留着、转给它，界面上调用它的三处（文件面板的节标题、移动项目时选目标的列表里「我的iPhone」那一节的标题、设置页「附件」里各个根文件夹的旁白）不动。
        - **设备名在建 `ExternalFolderMounts` 时传进去**：iPhone 还是 iPad 运行期间不变；`WorkspaceStore` 的初始化里先算出来，再分给 `localDevicePrefix` 和挂载表两处。
        - **重新选时照现在的取法改名，没有为「本地文件」另开例外**：对着已经挂着的「本地文件」再用「打开文件夹…」选一次「我的iPhone」（重复挂），或者它等重新授权时替它选「我的iPhone」，名字照原来的规则跟着选的文件夹重取（文件夹在外面改了名再选一次也这样），换成「我的iPhone」，改名经 `consumeShiftedWorkspaceNames` 报给上层，开着的标签页、收藏跟着改，还是原来那个工作区（ID 不变，按 ID 记的附件设置还在）。理由：用户自己再选一次就是按现在的规则挂；改名走的是现成、有用例的迁移，不会对不上；而移除再挂会把指着它的收藏、最近打开清掉（`broadcastDeletedPrefix`，读代码看到的），再选一次是换名字又留住收藏的办法。要不要连这条路也保留「本地文件」，待作者定。
        - **用例里怎么造「旧版存下的本地文件」**：照新实现挂上以后，把存进偏好的挂载表里这一项的名字改成「本地文件」，再退出 App 重开。旧版存的就是这三样（ID、名字、书签），格式没变。目录建一个叫「File Provider Storage」的临时文件夹，模拟器上它的 `localizedName` 也是这个（新挂的用例里断言过名字）。
        - **`makeStore` 固定当 iPhone**：原来不传设备名，跟着跑测试的模拟器走（iPad 模拟器上是「iPad」）；新用例要断言「我的iPhone」，固定下来，iPad 那一半单独传「iPad」。原有用例不看设备名，结果不变。
      - **用例**（`ExternalFolderNamingTests` 新增 4 条；`ExternalFolderMountTests` 新增 4 条）：
        - `ExternalFolderNamingTests`：两条路（显示名；显示名取不到、是空的或全是空白时的目录名）都叫「我的iPhone」「我的iPad」，显示名是它、目录名是别的也认；和节标题同一处拼（三节的标题逐个看）；别的名字照原来的取法（iCloud云盘、空名字叫「外部文件夹」、显示名优先、不修剪、大小写和空白不一样的不认、本来就叫「我的iPhone」的照原名）；地址栏：显示「iPhone/我的iPhone/a.md」，输入显示的路径、前缀写成「我的iPhone/」、前缀大小写不一样、省略扩展名、写成另一种设备的前缀，都落到这一篇（当前开着同一个根文件夹里的另一篇时也一样），根文件夹本身和里面同名的子文件夹各落各的，建议新建建在这个根文件夹里；「资料」排在前面、也有一篇 a.md，前缀多去掉一次就会落到它上面。iPhone、iPad 各一遍。
        - `testMountingTheWholeOnMyDeviceIsNamedAfterTheDevice`：iPhone、iPad 各挂一次「File Provider Storage」：那一行叫「我的iPhone」「我的iPad」，和节标题一样，地址显示「iPhone/我的iPhone/稿.md」；再挂一次还是这一行，不算改名；另挂一个本来就叫「我的iPhone」的文件夹，叫「我的iPhone 2」；退出 App 再打开名字不变，存下来的是去重之前的名字。
        - `testRowSavedAsLocalFilesKeepsItsName`：存成「本地文件」的那一行，退出 App 再打开、挂别的文件夹（整张表重新解析）、重新扫描、书签失效等重新授权，都还叫「本地文件」，ID、里面的文稿不变（钉原来的行为）。
        - `testPickingTheWholeOnMyDeviceAgainTakesTheNewName`：存成「本地文件」的那一行，重复挂、等重新授权时替它选，都还是这一个工作区、改叫「我的iPhone」，改名报给上层；移除以后重新打开是新的工作区，叫「我的iPhone」。
        - `testWindowCarriesTabsAndFavoritesWhenTheOldRowTakesTheNewName`：从窗口（`WindowModel.mountFolder`，「打开文件夹…」走这里）重复挂，开着的标签页、收藏跟着从「本地文件」改到「我的iPhone」上，不弹提示。
      - **在改之前的实现上**：包里的用例要用新接口，先把旧取法原样搬进 `ExternalFolderNaming`（「File Provider Storage」还叫「本地文件」）、App 改成取用它，在这一版上跑：`MarkdownCore` 302 条里 2 条失败，13 处（两条路的名字 11 处：显示名是它，显示名取不到、空的、两种全是空白，各 iPhone、iPad 一处，加显示名是它而目录名是别的 1 处；和节标题同一处拼 2 处）；地址栏那条、别的名字那条通过（`PathResolver` 没改）。模型用例在原来的 App 代码上跑（`App/Sources` 换回改之前的样子、只留新用例，跑完换回）：`ExternalFolderMountTests` 20 条里 3 条失败，26 处：新挂的名字 iPhone、iPad 各 7 处（名字、显示名、地址、另一个「我的iPhone」没加「 2」、列表、退出再打开以后的列表、存下来的名字），再选一次改名 10 处（重复挂 5 处、等重新授权时替它选 3 处、移除以后重新打开 2 处），窗口那条等不到改名、超时 2 处；钉「本地文件」不改名的那条通过，原来的 16 条通过。搬进包的那一版上，模型用例的结果和原来的 App 代码上一样。改的是取名，没有另做逐处改坏的反向核对。
      - **验证**：（iOS 27.3 模拟器，iPhone 13 mini 3E-6-早上）`MDMdEModelTests` 276/276（272 条加 4 条）；`ExternalFolderMountTests`（20 条）`-test-iterations 3` 共 60 次全过。`MarkdownCore` 302/302（298 条加 4 条），换一个新的构建目录从头构建零警告。Debug build-for-testing 清掉构建产物重建，零 Swift 警告（日志里唯一一行带 warning 的是 `appintentsmetadataprocessor` 自己的提示）。`App/UITests` 里没有用到「本地文件」、外部文件夹名字的用例，没有跑界面测试。`verify.mjs`、语言服务的测试没有重跑（没改 `src/`）。
      - **没验证的**：界面上没有看过（**未验证，待截图**）：文件面板「我的iPhone」节里那一行也叫「我的iPhone」的样子，iPad 上「我的iPad」；模拟器上「打开文件夹…」能不能选中「我的iPhone」本身、选到的目录是不是「File Provider Storage」没有试（截图那一步要先在模拟器上挂一次）。真机未验证：iOS 27 真机上选「我的iPhone」本身拿到的目录名是不是「File Provider Storage」、`localizedName` 给的是什么（这一行叫不叫「我的iPhone」全看它）。作者真机上已经挂着的那一行（2026-12-16 挂的）按代码存的是「本地文件」（作者没说过它在界面上叫什么），退出 App 再打开、回前台都仍叫「本地文件」，移除以后重新打开才叫「我的iPhone」；对着它再用「打开文件夹…」选一次「我的iPhone」也会改叫「我的iPhone」（见施工时定的）。
      - **读代码看到、没有改的**（**未验证**）：
        - 地址栏只写「我的iPhone/a.md」（省了「iPhone/」）时，「我的iPhone」被当成本机这一节的前缀，在这一节所有根文件夹里找 a.md，排在前面的根文件夹里有同名的就落到那里，不一定是「我的iPhone」这一行里的；地址栏建议新建时，同样的输入却建在这一行里（用临时探针跑过：「资料」排在前面也有 a.md 时落到 `Device:资料/a.md`；「我的iPhone/新.md」建议的是 `Device:我的iPhone/新.md`；探针跑完删了）。原来就这样（「iPhone/a.md」也在所有根文件夹里找），根文件夹也叫这个名字以后才碰得到。要不要让第一段正好是本机这一节里某个根文件夹的名字时先找那个根文件夹，待作者定。
        - 老式文件提供器（`NSFileProviderExtension`）的存储根也叫「File Provider Storage」，按目录名分不出来，挂那种提供器的根也会叫「我的iPhone」（原来叫「本地文件」，一样不对）；路径上也分不出（App Group 容器的目录名是 UUID，看不到组标识）。没有试过。
        - 设置页「附件」里每个根文件夹的旁白是「名字，节标题，…」，这一行读成「我的iPhone，我的iPhone，…」，读两遍。
        - 用户自己有个文件夹本来就叫「我的iPhone」又先挂了的话，后挂的整个「我的iPhone」叫「我的iPhone 2」（照去重规则），两行分不清哪个是哪个。
        - 移动项目时选目标的列表（`MovePickerSheet`）里，「本地工作区」「iCloud工作区」两节的标题是另写的字面量，没走 `sectionTitle`（「我的iPhone」那一节走了）。字一样，原来就这样，没动。

---

### 阶段 4：将预览前端迁出实验目录至 `Web/Preview/`

> 遵循 `docs/decisions.md:826-827` 既有约定；**必须在接入阶段 1 链接语言服务（`spikes/03-language-service`）之前完成**，后续语言服务照搬同一模式迁入 `Web/LanguageService/`（注：届时同步修正 `spikes/03-language-service/build.mjs:17` 的 `.pathname`）。

1. **目录迁移**：
   - 将 `spikes/02-preview-web/` 的生产源码（`src/`、`public/`、`package.json`、`package-lock.json`、`build.mjs`、`test/`）迁入 `Web/Preview/`（与原目录同为二级深度，`../../samples` 与 `../../scripts/third-party-notices.mjs` 相对路径不变）。
   - `spikes/02-preview-web/` 按冻结约定保留 `README.md` 注明已迁入正式目录 `Web/Preview/`，移除重复维护的生产构建产物（确保正式工程不再有任何指向 `spikes/` 的引用）。
2. **改造构建与白名单输出**：
   - `Web/Preview/build.mjs:15` 与 **`Web/Preview/test/verify.mjs:18`** 均改用 `fileURLToPath(new URL(..., import.meta.url))`（兼容含空格与非 ASCII 路径）。
   - 同步更新 `Web/Preview/build.mjs:119-121` 中的 `what`、`whatEn`、`generator` 字符串为 `Web/Preview/dist` 与 `Web/Preview/build.mjs`；将 `L102` 整目录复制 `public/` 改为**仅白名单复制 `index.html`**（避免混入 `demo.html` 或 `.DS_Store`）。
   - `Web/Preview/dist/` 改为**纯生产白名单输出**（`index.html`、`preview.js`、`preview.css`、`third-party-notices.json`、`vendor/`）；不再把 `demo.html`、`samples/`、`THIRD-PARTY-NOTICES.md` 混入 `dist/`（人类可读的 `THIRD-PARTY-NOTICES.md` 输出至 `Web/Preview/THIRD-PARTY-NOTICES.md`；测试静态资源由 `test/verify.mjs` 直接映射仓库顶层 `samples/` 与 `public/demo.html`，并为手动本地预览 `demo.html` 提供一个轻量脚本/参数或更新 README 说明）。
   - **GPLv3 第 6(d) 条约束（`docs/decisions.md:818-819`）**：继续将 `Web/Preview/dist/`、`Web/Preview/THIRD-PARTY-NOTICES.md`、锁文件、源码与构建脚本提交入库，确保打标签后可完整复现。
   - 新增产物一致性检查模式（`node build.mjs --check`），在临时目录重建并**同时**与 `Web/Preview/dist/` 及 **`Web/Preview/THIRD-PARTY-NOTICES.md`** 逐字节对比防漂移（失败时不覆盖现有产物）；注意 `build.mjs:71`（`elkInputs`）与 `L107`（`toDist`）改为基于实际 `outDir` 计算相对路径，不要硬编码 `'dist'`。
3. **清理 `project.yml`**：
   - 资源路径由 `spikes/02-preview-web/dist` 改为 `Web/Preview/dist`（确认 App 侧运行时读取的相对路径 `dist/...` 不变）。
   - 移除 `postBuildScripts` 中针对 `dist/samples`、`dist/demo.html`、`dist/THIRD-PARTY-NOTICES.md` 的黑名单 `rm -rf`（仅保留 Release 剔除顶层 `samples/`，并更新脚本名称/注释）。
   - 重跑 `xcodegen generate` 并分别验证 Debug 与 Release 构建产物目录。
4. **同步全仓库引用（含 Q9）**：
   - **`spikes/06-device-bench/`（Q9 已定）**：将 `spikes/06-device-bench/project.yml:25` 改为 `../../Web/Preview/dist` 并单独打包 `../../samples`，同步微调 `Sources/PreviewBench.swift:31`、`265` 路径与 `README.md:235`，重跑 `xcodegen generate` 并验证 `DeviceBench` 模拟器构建通过。
   - **`scripts/third-party-notices.mjs`**：更新 `--check` 默认校验路径至 `Web/Preview/THIRD-PARTY-NOTICES.md` 与 `Web/Preview/dist/third-party-notices.json`。
   - `Packages/MarkdownCore/Tests/MarkdownCoreTests/LegalNoticesTests.swift`（JSON 路径与 `notices.generator` 断言）。
   - `scripts/bootstrap.sh`、`scripts/gen-emphasis-fixtures.mjs`、`scripts/gen-inline-fixtures.mjs`。
   - `AGENTS.md`、`README.md`（含目录树索引）、`docs/decisions.md`、`docs/pitfalls.md`。
5. **审计补充（2026-12-15，施工前先看）**：
   - （已核对）`spikes/06-device-bench`（Q9）要改的不止第 4 步列的那几处。`Sources/BundleSchemeHandler.swift` 只认 `media/` 和 `distRoot` 两种路径，`samples` 挪出 `dist/` 单独打包以后，`mdpreview://app/samples/…` 的图片、视频会全部 404：要加 `samplesRoot`，并处理 `parts[0] == "samples"`。`Sources/PreviewBench.swift` 有 **4 处** `sample.text(in: schemeHandler.distRoot)`（现第 362、376、654、715 行）要改传样例目录。
   - （已核对）`build.mjs --check` 在临时目录重建时的相对路径：`esbuild` 设了 `absWorkingDir: root`，`metafile.outputs` 的键是相对 `root` 的路径，输出目录在 `os.tmpdir()` 下时形如 `../../../../var/…`。第 71 行取 `elkInputs` 的键要用 `path.relative(root, path.join(outDir, 'vendor/mermaid.min.js'))`（再把分隔符换成 `/`）；第 107 行的 `toDist` 要用 `path.relative(outDir, path.resolve(root, output))`，不能写成 `path.relative(outDir, output)`（那是拿 `process.cwd()` 当基准）；第 18 行的 `fs.rmSync(dist, …)` 在 `--check` 下必须跳过，只清临时目录。
   - （已核对）`test/verify.mjs` 里写死 `dist/samples` 的不止第 2 步提到的那一处：第 282 行的 `path.join(dist, 'samples/long-100k.md')` 也是。
   - （未核对）本节开头和第 2 步引用的 `docs/decisions.md:826-827`、`818-819` 已经后移，按内容找。

---

### 阶段 5：阶段 1 上架前剩余事项与低优观察项（不阻塞阶段 1–4）

#### 上架前主线事项（承接自旧审计与 `docs/roadmap.md`）

- **英文本地化（P1-16）**：接入 `.xcstrings` 与 `String(localized:)`，覆盖 SwiftUI 界面及模型层提示/默认文件名（按作者拍板当前暂留 `CFBundleLocalizations` 中的 `en` 声明以维持英文系统 `iCloud Drive > MDMdE` 名称）。
- **链接语言服务接入**：将 `spikes/03-language-service` 迁入 `Web/LanguageService/` 并经 `JSContext` 接入 `App/`（断链检查、反向链接、路径/锚点补全、改名同步引用）。
  接入时给它传一个和预览一致的 slugifier（2A 起预览按 `github-slugger`）：它现在用的 VS Code `githubSlugifier` 去首尾空格、同名顺延不查撞号（`# a`、`# a-1`、`# a` 出两个 `a-1`），补全出来的锚点会和预览对不上。它取标题文字时把图片的替代文字也算进去，这一点在它内部，改不了（`docs/decisions.md` ADR-003「2026-12-15 补」）。
- **iPhone Duo 布局适配**：2027 年 4 月起提交审核必须附 Duo 截图（见 `docs/safari-tabs.md` 与 `docs/roadmap.md`）。
- **合规与发行**：隐私政策网址、中国大陆 ICP 备案（需付费开发者账号与发布证书）、欧盟 DSA 经营者身份申报、正式上架及合并首份外部 PR 前的开源许可律师审阅（见 `docs/decisions.md` ADR-009）。

#### 已知观察项 / 有意取舍（记录在案，按需处理）

- **P1-8 预览媒体 4 MiB 窗口**：仅对 `bytes=N-` 开放式请求生效，播放器若发送显式整段区间会绕过。
- **P1-13 弹窗单一互斥槽**：异步错误弹窗会暂时关闭正在显示的 QuickLook 或文件选择器并在之后重开（丢失浏览位置）。
- **P1-14 下载活跃期续期**：封顶 300 秒；若断网时系统持续报「正在下载」，打开文稿需等 5 分钟才超时（以前 30 秒），需飞行模式实测决定是否调低。
- **P1-15 空云端首台设备**：全新 Apple ID 第一台设备且云端本来为空时，iOS 27 是否保证触发 `InitialSyncChange` 尚未实测。按 Q5，若不触发则会走超时回退提示并提供「重试」；须在真机核实，若确认 iOS 不触发，则在超时提示中补充「云端为空，以本机开始同步」入口，避免全新空账号无法开启。（1C 施工时已提前把「以本机开始同步」加进超时提示：按 Apple 文档这个通知只在首次下载前的本地写入被丢弃时才发，云端为空、本机又严格不写时很可能等不到；真机核实后若确认会触发，可以再决定是否去掉这个入口。）
- **P1-4 多类型剪贴板**：当前「凡带 `public.file-url` 就不当文字」，若某来源同时登记纯文字与文件 URL 会按附件插入。
- **OLED 切换整篇重套**：避免长文代码块接缝的取舍，可能带回长文滚动跳动，暂不算缺陷。
- **YAML 特殊标签**：显式 `!!set`、`!!omap` 渲染为空表，`!!binary` 按字节展开（旧小问题）。
- **UI 测试时序脆弱性**：iPhone 13 mini 上 `testCollapsedFileSheetShowsFiveButtons`（标题边距断言）与 `testRenameRightAfterCreateKeepsLatestText`（创建弹窗 Alert 未出现）在首轮连跑时偶发失败、随后在构建 35/36 单独复测 4 次全通过，未判定为回归（注意：与 iPad 上 `testRenameRightAfterCreateKeepsLatestText` 的 `UICollectionView` 崩溃不同，后者已在 **阶段 1E** 独立跟踪）。
- **外部文件夹的名字和整个「我的iPhone」（作者 2026-12-16 真机上看到；作者同日定：3E-6 做完以后在同一个会话里接着查。2026-12-17 只读调研查清：两个都是系统的限制，没有公开接口补得上，没改代码，改法待作者定）**：**2026-12-17 早上作者定**（看过问题清单以后）：整个「我的iPhone」那一行改叫「我的iPhone」（iPad 上叫「我的iPad」，和「文件」一致），已改（3E-6 补，`2192aaa`，见 3E-6「作者看过以后定的」里「挂整个「我的iPhone」时那一行叫「我的iPhone」」那一条）；已经挂着、存成「本地文件」的不改名，移除以后重新打开、或者对着它再用「打开文件夹…」选一次「我的iPhone」才换成新名字。别的照现状、不改：别的 App 的文件夹仍显示「Documents」（不做改名，挂上时不问名字）；挂整个「我的iPhone」时不加一次性提示。下面两处「读代码推的」和调研结论一致。依据是 Apple 开发者论坛上 DTS 的答复和本机 iOS 27.3 SDK 头文件；iOS 27 真机上选到的地址和各个名字没有亲眼看到，仍是未验证，核对步骤见下。原因和来源记在 `docs/pitfalls.md`「剪贴板、拖放与文件」，各个选项的做法和代价记在 `docs/decisions.md` ADR-007 末尾「2026-12-17 补：外部文件夹挂载的两个问题查清是系统的限制，改法待作者定」。
  - 用「打开文件夹…」挂「我的iPhone」里别的 App 的文件夹（例如 DJI Mimo），文件列表里这一项叫「Documents」，不是「文件」App 里显示的 App 名。`ExternalFolderMounts.friendlyFolderName`（`2192aaa` 起挪进 `MarkdownCore.ExternalFolderNaming`）已经先取系统给的显示名（`localizedName`），取到的就是「Documents」。读代码推的（未验证）：选到的是那个 App 容器里的 `Documents` 目录，App 名是「文件」App 自己套上的，公开接口不一定拿得到；拿不到的话，可能要让用户在斟酌里给这一项另起名字。**2026-12-17 查明**：选到的就是 DJI Mimo 数据容器里的 `Documents` 目录，「DJI Mimo」这个名字和图标是「文件」App 按 App 配上去的。第三方 App 拿不到这个名字：DTS 2022、2025 年都这样答复（Apple 开发者论坛 700624、797469；2025 年那次说这类信息不附在文件上，接口没有为此接好，返回 App 名还有隐私方面的顾虑），已有人报 FB19995901，本机 iOS 27.3 SDK 头文件里也没有新接口。挂两个这样的文件夹就是「Documents」「Documents 2」（读代码看到的）。**待作者定**：A 长按菜单里给外部文件夹的根加一个只改显示名的操作（名字只存在斟酌里，不动磁盘）；B 挂上时名字是「Documents」就问一次叫什么（存进 A 的字段）；C 通用的默认名；D 拖放挂载时读「文件」带的 `suggestedName`（未验证）；E 私有接口或读别的 App 容器里的文件（不做，违反 AGENTS.md 规则 4）。调研推荐 A 加 B；菜单项叫什么、弹框的措辞和默认值也待作者定。（2026-12-17 早上作者定照现状：仍显示「Documents」，A 到 D 都不做。）
  - 挂整个「我的iPhone」，里面各个 App 的文件夹都不显示。读代码推的（未验证）：那些文件夹不在选中的目录里，是「文件」App 从各个 App 的容器拼起来显示的，斟酌逐个读目录读不到；可能只能提示用户把 App 的文件夹单独挂上。**2026-12-17 查明**：「我的iPhone」是「文件」App 把本机文件提供器的存储目录（形如 `…/Containers/Shared/AppGroup/<UUID>/File Provider Storage/`）和各个开了文件共享的 App 的 `Documents` 拼成的一节，选它只拿到前一个目录，权限也只管它；各个 App 的文件夹在磁盘上不在它下面，没有公开接口列出来（DTS 2023、2025 年，Apple 开发者论坛 722881、797476；已有人报 FB19995978）。直接放在「我的iPhone」根下的文件夹和文稿照常读写。这一行显示为空还可能是 ADR-007 开头「已知问题」记的书签过一阵访问失效（论坛 807611，FB21290658，DTS 2026 年 1 月说看来是系统缺陷、原因不明），要按下面真机核对的第 2 步分开。**待作者定**：照样能挂，挂的时候提示一次「各App的文件夹要单独打开」一类的话（措辞、用轻提示还是提示框待定；「File Provider Storage」不是「我的iPhone」独有的目录名，老式文件提供器的存储根也叫这个，措辞要对两种都说得通）；这一行现在叫「本地文件」，照旧还是改叫「我的iPhone」「我的iPad」（会和文件面板的节标题重名），也待定。调研推荐照样挂、提示一次；不建议不让挂（直接放在里面的东西是正当用途）。（2026-12-17 早上作者定：照样能挂，不加一次性提示；这一行改叫「我的iPhone」「我的iPad」，已改，`2192aaa`；已经挂着、存成「本地文件」的不改名。）
  - **建议作者在真机上核对**（调研给的步骤；做了才知道 iOS 27 真机上是不是这样，做完把结果记回这里，没做的仍算未验证）：
    1. 整个「我的iPhone」那一行：先看它在斟酌文件面板里叫什么。2026-12-16 挂上的那一行预期仍是「本地文件」（存下来的名字不改，`2192aaa` 起新挂的才叫「我的iPhone」）；对着它再用「打开文件夹…」选一次「我的iPhone」，预期改叫「我的iPhone」，开着的标签页、收藏跟着走（要是先做第 2 步的「从列表中移除」再重新选，也叫「我的iPhone」，只是指着它的收藏、最近打开在移除时清掉了）。然后在「文件」App 里直接在「我的iPhone」下新建一个文件夹「斟酌测试」，回到斟酌（回前台会重新扫描），展开那一行：预期看得到「斟酌测试」，看不到 DJI Mimo、斟酌等 App 的文件夹。看完把「斟酌测试」删掉。
    2. 同一行如果展开是空的：先在「文件」里看「我的iPhone」根下是不是本来就只有 App 的文件夹，没有直接放在根下的东西。如果根下明明有东西、斟酌里却是空的：把这一行「从列表中移除」，再用「打开文件夹…」重新选「我的iPhone」，看能不能恢复（重新选回来的那一行叫「我的iPhone」，不再叫「本地文件」）。恢复了就是 FB21290658 那个缺陷（过一阵访问失效）；请记下大约隔了多久、中间有没有重启过手机，再看这一行有没有显示「暂时无法访问这个文件夹」。
    3. DJI Mimo 那一行：展开后对照「文件」里的「我的iPhone › DJI Mimo」，内容应该一样。不要改、删别的 App 文件夹里原有的文件；要试读写就新建一篇 `.md`，试完删掉。
    4. 再挂一个「我的iPhone」里别的 App 的文件夹（任选一个有文件夹的 App）：预期斟酌里出现「Documents 2」。移除其中一个，看另一个会不会改回「Documents」，开着的标签页会不会跟着走。
    5. （可选，要用 Xcode 连真机跑调试构建）在 `WorkspaceStore.mountExternalFolder` 开头临时打印 `url.absoluteString`、`nameKey`、`localizedNameKey`，在真机上分别选「我的iPhone › DJI Mimo」和「我的iPhone」本身，把这两行日志发回来。这是确认 iOS 27 真机上地址长什么样的唯一办法。打印完删掉，不提交。
    6. DJI Mimo 下次从 App Store 更新以后，打开斟酌，看那一行还能不能照常展开、打开里面的文件。别的 App 容器路径里的 UUID 可能随更新变，书签能不能跟上没有验证过。
    7. 在 iPad 上的「我的iPad」把第 1 步和第 3 步各做一次（新挂的整个「我的iPad」那一行预期叫「我的iPad」）。
  - **值得做的模拟器实验**（还没做。模拟器的沙盒比真机松，`docs/pitfalls.md` 记过 iOS 27.3 模拟器上开始访问几乎总是成功，权限类的结果不能当真机结论，名字和路径可以参考）：
    1. （核对问题①里推断的部分）做一个最小的探针 App，用另一个包名，打开 `UIFileSharingEnabled` 和 `LSSupportsOpeningDocumentsInPlace`，启动时往 `Documents` 里写一篇 `a.md`，装进 iOS 27.3 模拟器。用斟酌的调试构建（或者单独的探针页）从「打开文件夹…」选「我的iPhone › 探针」，打日志：`url.absoluteString`、`path`、`resolvingSymlinksInPath()`；资源值里的 `nameKey`、`localizedNameKey`、`volumeLocalizedNameKey`、`ubiquitousItemContainerDisplayNameKey`、`isUbiquitousItemKey`、`canonicalPathKey`；对这个目录和它的上一级各调一次 `FileManager.displayName(atPath:)` 和 `componentsToDisplay(forPath:)`；`getFileProviderServicesForItem(at:)` 返回的服务名；`NSFileCoordinator` 协调读拿到的 URL；上一级容器能不能列出来。
    2. 在同一台模拟器上选「我的iPhone」本身，记下 URL 和各个名字键。用「文件」在「我的iPhone」根下新建一个文件夹，再删一个文件让它生成 `.Trash`，回到斟酌看这一行显示什么、叫什么，确认探针 App 和斟酌自己的文件夹都不出现。顺便看选择器里能不能点「打开」选中根本身。
    3. （给问题①的方案 A、B 摸底，先把现在的行为钉住）做两个包名不同的探针 App，分别挂上它们的 `Documents`，看列表里「Documents」和「Documents 2」怎么命名；移除第一个，看第二个改名以后标签页、收藏、会话怎么迁移。
    4. （决定问题①的方案 D 值不值得做）在 iPad 模拟器上分屏，把「文件」里「我的iPad › 探针」拖进斟酌的文件面板，在 `handleDroppedFolders` 里打出 `NSItemProvider.suggestedName` 和 `registeredTypeIdentifiers`，看是不是「探针」。
    5. 把文件夹选择器的 `directoryURL` 设成「我的iPhone」的根或者某个 App 的文件夹，看选择器会不会停在那里。这是给「挂完根以后接着让用户选 App 的文件夹」一类的流程摸底；论坛上有 `directoryURL` 被忽略的报告。
    6. （核对问题②的判定会不会误判）找得到老式（`NSFileProviderExtension`）的示例文件提供器的话，装进模拟器，看选它的根时目录名是不是也叫「File Provider Storage」、斟酌会不会也把它叫成「我的iPhone」（`2192aaa` 以前叫「本地文件」；按目录名认，读代码看会）。
- **「在“文件”中显示」用的 `shareddocuments://` 地址 Apple 没写进文档（2026-12-17 查上一条时看到，待作者定；同日早上作者定留着）**：**2026-12-17 早上作者定：留着，照现状**（单独问的，作者答「留着」）：长按菜单的「在“文件”中显示」和设置里的「在“文件”中打开iCloud文件夹」都不改，没改代码。调的是公开接口，靠的是没写进文档的地址，系统哪天不认了就提示打不开、不会崩溃，作者接受这个依赖；按规则 4 怎么算记在 `docs/decisions.md` ADR-007 末尾「2026-12-17 补：挂整个「我的iPhone」时那一行叫「我的iPhone」，外部文件夹别的照现状」（随 `2192aaa` 提交）。下面是原来的记录。文件、文件夹长按菜单里的「在“文件”中显示」（`WindowModel+FileOperations.swift` 的 `revealInFilesApp`）和设置里的「在“文件”中打开iCloud文件夹」（同一个文件里的 `revealICloudContainerInFilesApp`）都是把文件地址的 scheme 换成 `shareddocuments` 交给 `UIApplication.open`，打不开就提示「“文件”App打不开这个位置。」。这个地址 Apple 没有写进文档，DTS 在 Apple 开发者论坛 797469（2025 年）说不应依赖它。调的是公开接口 `open(_:options:completionHandler:)`，算不上私有接口，但靠的是没写进文档的行为，和 AGENTS.md 规则 4「只用公开接口」有关：要不要留，留的话系统哪天不认了怎么办（现在是打不开就提示，不会崩溃），待作者定。来历：v0.1.3 审计（`docs/audit-v0.1.3.md`，已删，原文见 git 历史）按规则 4 提过这一处，0.1.4 把这一项去掉（`docs/safari-tabs.md`：「后一项依赖未公开的地址」），0.1.7 照作者要求把长按菜单整体换回 0.1.3 时又加了回来；作者当时有没有就规则 4 拍过板，文档和提交说明里都没写。

---

## 五、统一自动化验收命令

按改动范围运行对应命令（全部须通过且 Swift 6 零警告）。注：2026-12-15 升级 Xcode 27.3 后，部署目标仍为 `27.2`，日常模拟统一在 `OS=27.3`（24C64）上运行；本机 `xcrun simctl list devices available` 已包含 `iPhone 13 mini`（`21DBB9FB-...`）与 `iPad Pro 13-inch (M5)`，另存在 2 台重名 `iPhone 18 Pro Max`（指定该机型时建议用 UDID）。临时 `Testing.xcconfig` 须定义 `PRODUCT_BUNDLE_IDENTIFIER = $(TEST_ID_$(TARGET_NAME))` 及 `TEST_ID_MDMdE`、`TEST_ID_MDMdEUITests`、`TEST_ID_MDMdEModelTests`（勿提交入库），避免覆盖模拟器上已装 App：

```bash
# 1. 纯逻辑包（无 UIKit 依赖）
(cd Packages/MarkdownCore && swift test)

# 2. CLA 与第三方声明脚本测试/校验（third-party-notices 部分 2C 起可用）
node --test scripts/cla.test.mjs
node --test scripts/third-party-notices.test.mjs
node scripts/third-party-notices.mjs --check

# 3. 预览管线（阶段 4 迁移后将路径改为 Web/Preview，并补跑 node build.mjs --check）
(cd spikes/02-preview-web && node build.mjs && node test/verify.mjs)

# 4. 链接语言服务（改动或迁移时；AGENTS.md 要求跑完两套测试含关 JIT）
(cd spikes/03-language-service && node build.mjs \
  && node test/bare-vm.test.mjs 1000 \
  && node --jitless test/bare-vm.test.mjs 1000 \
  && /System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc --useJIT=false test/jsc-driver.js)
# macOS 上 jsc 不在默认 PATH 里（which jsc 找不到），要写系统框架里那一份的全路径；
# 实验 03 README 里直接写 jsc，是 Linux 上 WebKitGTK 的装法

# 5. 生成正式工程并运行模拟器模型单测（hosted test，须带 -xcconfig 避免覆盖已装 App）
xcodegen generate
xcodebuild -scheme MDMdE -xcconfig /path/to/Testing.xcconfig \
  -destination 'platform=iOS Simulator,name=iPhone 13 mini,OS=27.3' \
  -only-testing:MDMdEModelTests test

# 6. 模拟器构建（含 UI 测试目标）与 Release samples/白名单抽查
xcodebuild -scheme MDMdE -destination 'generic/platform=iOS Simulator' build-for-testing
xcodebuild -scheme MDMdE -configuration Release -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/mdmde-rel build
APP=/tmp/mdmde-rel/Build/Products/Release-iphonesimulator/MDMdE.app
test ! -e "$APP/samples" && test ! -e "$APP/dist/samples" && test ! -e "$APP/dist/demo.html" && test ! -e "$APP/dist/THIRD-PARTY-NOTICES.md"
# 阶段 4 后另核对 ls "$APP/dist" 仅含 index.html preview.css preview.js third-party-notices.json vendor

# 7. 专项 UI 回归（使用临时 -xcconfig 独立包标识，避免覆盖已装 App）
# 阶段 1E：iPad 边栏改名与左滑删除稳定性（5 轮）+ iPhone
xcodebuild -scheme MDMdE -xcconfig /path/to/Testing.xcconfig \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5),OS=27.3' \
  -only-testing:MDMdEUITests/MDMdERegressionTests/testRenameRightAfterCreateKeepsLatestText \
  -test-iterations 5 test
xcodebuild -scheme MDMdE -xcconfig /path/to/Testing.xcconfig \
  -destination 'platform=iOS Simulator,name=iPhone 13 mini,OS=27.3' \
  -only-testing:MDMdEUITests/MDMdERegressionTests/testRenameRightAfterCreateKeepsLatestText test

# 阶段 2B：顶栏收起态小胶囊点按区与恢复
xcodebuild -scheme MDMdE -xcconfig /path/to/Testing.xcconfig \
  -destination 'platform=iOS Simulator,name=iPhone 13 mini,OS=27.3' \
  -only-testing:MDMdEUITests/MDMdERegressionTests/testScrollChromeRestoresAfterRotationAndForeground test

# 8. 阶段 4 后（Q9）：验证 DeviceBench 同步更新后仍可构建
(cd spikes/06-device-bench && xcodegen generate \
  && xcodebuild -scheme DeviceBench -destination 'generic/platform=iOS Simulator' build)
```

---

## 六、需要人在真机上验收的清单（合并去重，未验证）

涉及输入法、手势、动画、系统弹窗、双设备 iCloud、File Provider 权限与视觉表现，均**尚未在真机验收**：

### 数据安全与双真机 iCloud

- [ ] **仅改时间戳与写盘中途持续输入**：另一台设备或电脑端保存相同内容（或只更新时间戳）后，在本机继续打字（含停笔 2 秒自动保存途中与刚触发外部重载 260ms 内继续打字），确认文字仍在、编辑器文末空行未被抹掉，且连续自动保存不触发误重载；在慢速/iCloud 文稿异步保存期间立即切换或新建标签页，确认不覆写新标签页。
- [ ] **移出/删除后的离开保护**：从「文件」App 打开外部文稿或工作区文稿，编辑后在外部移出工作区或删入废纸篓；尝试普通返回、同标签切换文稿、关闭标签页，确认弹出另存副本/放弃/取消提示且不写回旧路径（放弃关闭后不进入「最近关闭」）；双窗口共享时逐次关闭，确认仅在最后一个窗口离开时触发；删除横幅点显式关闭仍可直接放弃。
- [ ] **单文件书签与重启恢复**：从「文件」App 单独打开未挂载文稿，输入后 1 秒内关闭最后一个标签页，检查「最近关闭」、重启恢复与书签失效后的重新授权提示；打开未修改的 UTF-16/GB18030 只读文稿后直接关闭标签页，确认不被误拦。
- [ ] **双真机真实 `NSFileVersion` 冲突**：冷启动不抢建「斟酌笔记 2」（3E-6 第 5 件起 App 不再自己建「斟酌笔记」，这一句改看下面 3E-6 第 5 件那一条）；制造真实冲突后依次测「保留我的版本」「重新载入磁盘版本」「选择历史版本」，确认不重锁死循环、不漏备并发版本；选历史版本时另一台设备恰好又存了一版，应不覆盖、提示重新选择（2B）；测试 75+ 汉字长文件名冲突备份落盘；无本机改动但有冲突时，直接关闭标签页/切文稿应弹出准确文案的补救框且不泄漏会话，关闭「使用iCloud云盘」应被中止。
- [ ] **首次同步、差异选择、超时与换号隔离（Q5–Q6）**：
  - 全新 Apple ID 第一台设备开启「同步设置与个人收藏」，核实 iOS 27 是否触发 `InitialSyncChange`（开关旁边应先转圈）；断网/超时场景确认提示并回退开关为关闭、提供「重试」与「以本机开始同步」按钮，点「以本机开始同步」后设置与收藏能传到第二台设备。
  - 双设备存在差异时首次开启同步，分别验证「以云端为准」「以本机为准」（含本机默认值覆盖云端非默认值）与「取消」；完成首同步后（即便全默认且零收藏）冷重启 App，确认直接恢复同步、不重复弹窗。
  - 切换 Apple ID 后，确认原本开启的同步开关自动关闭，并在下次打开 App（或当前前台）时提示一次，旧账号偏好与收藏不出现在新账号中。
  - 断网下打开同步、超时后点「以本机开始同步」，再恢复网络（云端原来就有另一台设备的设置与收藏）：应当弹差异选择。这依赖系统在首次下载时发 `InitialSyncChange`；如果实际发来的是 `ServerChange`，App 会按平时同步直接套用云端、不再问，要回来改（审计提出的风险，没有改代码，见 `docs/decisions.md` 1C 的审计跟进）。
- [ ] **大文件下载与飞行模式**：大于 50 MB 云端音视频/长文按需下载超过 30 秒不提前超时；飞行模式下打开云端未下载文稿，确认超时等待时长是否可接受。

### 剪贴板、文件与外部集成

- [ ] 从「文件」App 拷贝或拖入 `.json`、`.csv`、`.md`、`.swift` 等文本文件，确认按附件保存而非插入 `file://` 路径；拷贝/拖入 JPEG、HEIC、GIF 与含 HDR GainMap 照片，确认同秒连插不互相覆盖、原格式/动图/方向保留；新建/改名含 `👨‍💻`、`🏳️‍🌈` 等 ZWJ 字符的文稿与附件文件夹、粘贴含 ZWJ 的附件名，确认通过且 iCloud 同步正常。
- [ ] 从「文件」App 打开 `Documents/` 下隐藏文件（如 `.gitignore`），确认原地登记不挪入「外部文稿」；别的 App 用共享菜单交来的拷贝仍挪进「外部文稿」（2B 起只认 `Documents/Inbox` 和临时目录，真机上这类拷贝是不是都落在这两处未验证）；独立外部单文件不显示「重新命名」，移除文案明确无损。
- [ ] 挂载数千文件的文件夹，连续创建/改名，检查主线程流畅度。（原来还有「触发、取消全局替换统计」，2026-12-16 全局替换去掉了。）

### 编辑器、输入法与预览

- [ ] 文末无尾换行时点格式栏或按 `⌘B`/`⌘I`，标记插在文末不甩回行首；已闭合 YAML 头/代码块后回车的新空行可用格式栏；未闭合围栏、未闭合公式块内边写边换行，缩进代码块隔着空行往下续写，旧末行下圆角及时刷新（2B）；文末按两次回车切去别的 App 再回来，确认选区、撤销与空行保留。
- [ ] 开行号检查文末空行行号、行首/行尾行内代码胶囊圆角不被裁；切换 OLED 纯黑模式滚到长文底部检查代码块接缝；中文拼音组字期间点地址栏 `×` 立即清空；实验 01 遗留真机项（第 7、13、14、16 题）与编辑菜单链接打开。
- [ ] 预览点击中文、重名（`# a` / `# a-1` / `# a`）及特殊英文标题（`# content`、`# Links`、`# Images`、`# Name`）`#锚点`、脚注链接与「回到顶部」（`#top`），确认滚动精准且底部脚注不破坏并排滚动同步；浅色下打开 5 张以上 Mermaid 图的文稿，渲染途中切深色再切回浅色，确认无串色缓存且屏外图表正常重绘。
- [ ] 长按工作区链接点「拷贝链接」确认无 `mdmde-asset://` 前缀；播放本地较大视频（含拖动进度条不阻塞同页图片）与预览音频；在预览或并排模式下从外部改名/跨目录移动当前文稿，确认阅读位置不重置且相对路径图片仍正常加载（3E-6 第 3 件 `e3a3f25` 起改名那一下文稿页不再闪、预览不重建，和下面 3E-6 第 3 件那一条一起看）；同一个标签页换到一篇已在别的窗口打开的文稿，预览从那一篇自己的位置开始（2B）。

### 界面、导航、键盘与打包

- [ ] iPhone 竖屏编辑正文或开启查找栏期间边缘右滑返回、点链接、切页或 `⌘W` 关页（含键盘收起动画中途或查找未关闭时释放会话），确认底部常驻文件面板与 5 键控制栏正常回归；在标签页总览关闭未保存/锁定文稿，确认淡出后补救框正常弹出且不锁死设置/共享。
- [ ] 无障碍超大字号（AX3–AX5）下下滑收起顶栏，确认高度严格变小；手机竖屏与横屏收起顶栏后，点小胶囊**上方与下方**留白（靠近顶栏上沿与底边）均可展开顶栏且不穿透给正文，横屏的小胶囊和改前一样大、位置不变（2B 只挪了透明点按层）；浅色/深色切换检查已选标签胶囊边框与底色。
- [ ] iPad 边栏展开状态下新建文稿后立即左滑「重新命名」，**随后左滑「删除」→ 弹窗确认**，连续多次操作确认列表更新流畅、不闪退。另外左滑「删除」或「移除」后在确认框点「取消」，被滑的那一行和列表末尾一行都还在；左滑出来的红色按钮和改前一样（1E 起不带 destructive 角色，改用红色着色）。iPhone 的文件面板里同样看一遍。
- [ ] iPad 宽屏与手机横屏标签栏：单起始页不显示 `×`、点左侧 `×` 不误触前标签、展开/收起边栏时当前标签自动居中；外接键盘在文件树中按方向键仅移动高亮、按回车打开（2B，模拟器测不了）：
  - 方向键只移动高亮，不开标签页，停在图片、PDF 上也不弹全屏预览；回车打开高亮的那一篇，只开一次；没有高亮时回车不做事。
  - 改名弹框、地址栏、编辑区里按回车照常，不被文件列表拦下。
  - 点按一行、VoiceOver 双击照常打开；VoiceOver 读成「已选中」的只有高亮那一行。
  - 切标签页、改名、删除当前文稿以后高亮回到当前文稿；方向键移开以后点回编辑区，高亮留在原处（作者定，同「文件」App）。
  - 平时（没接键盘）当前文稿那一行有系统的选中底色，文件夹里的文稿也有（`555b2bb` 补修后模拟器上看过），深色模式下也看一眼；方向键能走进展开的文件夹，文件夹行本身停不上去。
- [ ] iPad 双窗口同开一篇文稿，关闭窗口 1 后验证窗口 2 链接点击、Toast、保存失败提示与标签页重启恢复正常。`717116f`（各窗口状态收成一个结构体）之后这一项要重看，另加：
  - 在一个窗口里打字，另一个窗口的编辑区跟着变；两个窗口各自滚动，互不带着走。
  - 两个窗口都开并排：各自的编辑区和预览互相带着滚，拖一个窗口的预览不会让另一个窗口滚。
  - 一个窗口仅预览、另一个窗口编辑：预览跟着另一个窗口的输入更新，阅读位置不跳。
  - 关掉一个窗口以后，剩下那个窗口的滚动位置、光标、查找栏不受影响；标签页总览里两个窗口各自的缩略图是自己的画面。
- [ ] 3B 拆文件时改了写法的三处（模拟器上有模型测试，真机上没看过，顺手看一遍）：
  - 退出 App 再打开，标签页、选中的那一个、「最近关闭」都还在；期间在别处删掉其中一篇，那一页换成起始页并提示一次，再打开不重复提示。
  - 文件列表里剪切后「在此处粘贴」只能粘一次，拷贝的可以连着粘；剪切的项目被改名后仍能粘贴，被删掉后「在此处粘贴」不再出现。
  - 外部文稿有没保存的改动时连着关几个标签页，存盘期间常驻文件面板不弹出来，存不进时补救框照常弹。
- [ ] 3C：iPad 上开两个窗口（模拟器上只有模型测试，界面测试开不了第二个窗口）：
  - 窗口一长按一篇文稿点「删除」，确认框先不答；到窗口二把这篇改名，或者删掉，或者从别的文件夹移一篇同名的进来选「替换」。回到窗口一，确认框应当已经自己收起，文件列表是改过以后的样子。「重新命名」的输入框、「移除」外部文件夹的确认框、移动时「已存在」的询问框同样各看一遍。
  - 确认框自己收起以后，窄屏的常驻文件面板、键盘和别的弹窗照常（不卡住、不留一层灰）。带输入框的「重新命名」收起时键盘跟着收。
  - 窗口一在一篇有冲突的文稿上换文稿，补救框先不答；到窗口二打开这一篇，处理掉冲突，再把它删掉。回到窗口一，补救框应当已经收起，这一页是起始页。
  - 「新建文稿」的命名框开着时，在窗口二把目标文件夹删掉：命名框不收（有意的），点「创建」报「新建文稿失败」，被删的文件夹没有被建回来。
- [ ] 3D 拆文件时改了写法的两处，和只搬了位置但模拟器上走不到的一处（真机上没看过，顺手看一遍）：
  - 给本地工作区和 iCloud 工作区里的根文件夹各设一个不一样的附件位置，改名以后设置还在；删掉这个文件夹再建一个同名的，设置回到默认。在「文件」App 里删掉「斟酌笔记」以后，把别的文件夹改名成「斟酌笔记」，它原来的设置还在。
  - 从「文件」App 原地打开一篇外部文稿，再打开同一篇，「外部文稿」下只有一条；在「文件」App 里把它改名或移到别的文件夹，App 里这一条跟着改，还能编辑保存；在 App 里「移除」它，原件留在原处。退出 App 再打开，这几种情形下列表都和退出前一样。
  - 挂载、重新授权、移除外部文件夹只搬了位置、没有改写法，但安全作用域在模拟器的用例里走不到：挂一个「文件」App 里别处的文件夹，退出 App 再打开，里面的文稿还能读写；让书签失效后重新授权，移除以后再挂回来，各看一遍。（3E-4 把这一块的写法改了，改看下面 3E-4 那一项。）
- [ ] 3E-1 改了写法的三处（模拟器上有模型测试和包里的单元测试；真机、双设备上没看过，和上面「双真机」那几项一起看；3E-6 第 4、5 件做完以后，收藏和补建「斟酌笔记」这两条改看 3E-6 那一项）：
  - 第二台设备打开「同步设置与个人收藏」并选了以云端为准，云端收藏指的文件还没同步下来时，在这台设备上加一条收藏：第一台设备上原有的 iCloud 收藏都还在；文件同步下来以后，那几条收藏自己出现在第二台设备上。（3E-6 第 4 件起那几条一开始就在起始页上、灰着，下来以后变正常，改看下面 3E-6 第 4 件那一条。）
  - 在一台设备上关掉「使用iCloud云盘」，或者换一个 Apple 账号：另一台设备上的 iCloud 收藏不受影响。
  - 打开「使用iCloud云盘」：容器里没有「斟酌笔记」就建一个，容器里已经有别的文件夹时也建；第二台设备打开时不出现「斟酌笔记 2」（等元数据初扫完成再补建这条路只有单元测试，模拟器上没有元数据查询）。在「文件」App 里删掉「斟酌笔记」以后切到后台再回来、退出 App 再打开，它都不会自己回来；关掉开关再打开才补建。（3E-6 第 5 件起 App 不再自己建，打开开关时问一次，改看下面 3E-6 第 5 件那一条。）
  - 「初扫完成后再留 5 分钟」的宽限期在界面上看不出来（云端的收藏记录没有地方看），只有单元测试，不列进人工验收。（3E-6 第 4 件把宽限期删了，这一条没有了。）
- [ ] 3E-2 改了重新扫描时工作区列表换上的时机（模拟器上有模型测试；真机上没看过，顺手看一遍）：文件面板开着，在「文件」App 里往「我的iPhone › 斟酌」和「iCloud云盘 › 斟酌」里新建、改名、删除文件夹，回到斟酌，列表跟着变、不闪退，新出现的文件夹展开就有内容。在斟酌里新建、改名、删除根文件夹，开关「使用iCloud云盘」，挂载、移除外部文件夹（这两样的先后 3E-2 没有改；挂载的先后 3E-4 改了，见下面 3E-4 那一项），各看一遍。
- [ ] 3E-3 改了 iCloud 文件同步状态和按需下载的写法（模拟器上有模型测试和包里的单元测试，但模拟器里没有真的 iCloud 文件；和上面「大文件下载与飞行模式」一起看）：
  - 文件面板开着，点开一篇云端还没下载的文稿：这一行和它上面各级文件夹的云朵徽标变成下载中，下完以后徽标消失。长按一个有未下载文件的文件夹点「立即下载」：里面的文件逐个下完，文件夹的徽标最后消失，途中不出现「立即下载」又冒出来的情形。
  - 下载途中关掉这个标签页：徽标回到未下载，不是出错，再点能重新下。飞行模式下点开：超时以后徽标是出错，长按还有「立即下载」，恢复网络以后重试成功。
  - 另一台设备改了一篇本机已经下载过的文稿：本机这一行显示云端有更新，长按「立即下载」拉到最新；不去点它、等系统自己同步完，徽标也会消失，不卡在出错或上传中。
  - 在本机改一篇 iCloud 文稿：上传中的徽标出现，传完消失。
  - 文件很多的 iCloud 文件夹批量下载时，文件面板滚动不卡（这次把几张状态表并成了一个被观察的属性，实时元数据每刷新一次，屏幕上不在 iCloud 里的文件行也会重新求值；没有量过）。
- [ ] 3E-4 把外部文件夹的挂载表收成了一个类型，安全作用域的开始、结束改成靠凭据配对，挂载时工作区列表改成等扫描完再换（模拟器上有模型测试，开始、结束访问是换成记账的假调用核对的；真的文件提供器、真的安全作用域只有真机上有）：
  - 用「打开文件夹…」挂一个「文件」App 里别处的文件夹（「我的iPhone」里别的 App 的文件夹、第三方文件提供器里的各试一个）：它在文件面板里出现的时候里面的文件已经在，不再先露一个空行；面板展开并滚到它。文件多的文件夹要等扫描完才出现，中间有没有让人以为没反应，看一眼。
  - 退出 App 再打开：外部文件夹还在，里面的文稿能打开、能存。同一个文件夹再挂一次，不出现第二份。（作者 2026-12-16 真机上看过一部分：挂过的文件夹从多任务里划掉再打开都还在，挂过的有别的 App 的文件夹，例如 DJI Mimo，和整个「我的iPhone」；里面的文稿能不能打开、能存，再挂一次会不会出现第二份，没说，未验证。挂上以后名字和内容的两处问题见阶段 5「已知观察项」。）
  - 让一个外部文件夹的书签失效（在「文件」里把它删掉再建一个同名的、或者卸掉提供它的那个 App），重开 App，这一行变成等重新授权。重新授权时分别选：原来的文件夹；改了名的文件夹（工作区跟着改名，开着的标签页和收藏跟着改）；另一个已经挂着的文件夹（两行并成一行，扫描回来之前等重新授权的那一行还在，属于正常）。
  - 挂着两三个外部文件夹，各开一篇文稿并改几个字；移除其中一个（它马上从列表里消失），再挂一个新的：别的文件夹里开着的文稿照样能存，文件面板里别的文件夹照样能展开、能新建（每次挂载、移除，所有外部文件夹的访问都会放掉再重新开始，中间有一小段没有占着，真机上没有验证过）。
  - 反复挂载、移除、重新授权十来次以后，剩下的外部文件夹都还读写得了（开始、结束配错的话，表现是某个文件夹突然读不了）。
  - 挂着五六个外部文件夹时，挂载、移除那一下界面卡不卡（重新解析在主线程上，没有量过）。
- [ ] 3E-5 把几处写了几遍的代码并成一份（模拟器上有模型测试，新建的入口另有界面回归用例；真机上没看过，顺手看一遍）：
  - 文件面板「＋」、「本地工作区」「iCloud工作区」分区空着时、长按「在此处…」「在此目录…」里的新建文稿和新建文件夹，起始页的「新建文稿」：编辑区或地址栏里有键盘时去点，键盘先收起再弹命名框；建议的名字不和那个位置已有的重名；「＋」弹的命名框带长按提示，别的入口不带。
  - 全局替换去掉以后（同日作者定）：地址栏全文搜索（`%`）的结果上面只剩「找到N处」那一行，没有「替换…」；点结果照常打开到那一行，当前文稿里的查找、替换照旧。
  - 把文件夹里的文稿、子文件夹挪到 iCloud 或本机的根目录：只展开目标那个分区，滚到挪过去的那一项，挪的是文件夹就展开它；开着的标签页跟着改到新位置。
  - 两个窗口同开一篇时链接、提示、保存失败交给哪个窗口，看上面「iPad 双窗口同开一篇文稿」那一项。
- [ ] 3E-6 改了行为（模拟器上只有模型测试；做完一件补一件的结果）：
  - 第 1 件（`3262bb9` 做完；模拟器上只有模型测试。模拟器没登录 Apple 账号，横幅、补救框、提示在界面上都没有看过，截图和用词待作者定）：
    - 开着一篇改过、还没存进去的 iCloud 文稿时让 iCloud 变成用不了：标签页留在原页，编辑区不能再打字，横幅标题「iCloud不可用，无法保存更改」（云朵带斜杠的图标）；横幅上「另存副本」能另存进「外部文稿」，点过以后关这个标签页不问、直接关掉（3E-6 补，`0935541`，见第 2 件那一条）。没点过「另存副本」时关这个标签页弹补救框，标题「iCloud不可用，无法保存“文件名”」，点「另存副本」以后「外部文稿」里有一份「文件名 (未保存的更改 时间)」，内容是刚才的字，标签页关掉；点「取消」留在原页。没改动的文稿照旧换成起始页。iCloud 恢复以后这一页仍是锁着的，原件不被这一页改写；横幅标题跟着变成「无法保存更改」（横幅开着时就变），这时关它，补救框标题是「无法保存“文件名”」（2026-12-17 早上作者定，`96fab1c`；模拟器上只有模型测试）。iCloud 仍不可用时切到别的 App 再回来，看横幅标题会不会闪一下去掉「iCloud不可用，」（读代码推的：回到前台重新探容器的那一小段按定的规则不带）。这种情形不好造：切去「设置」时 App 进后台会先存一遍，要先让存盘失败；或者在 iPad 上把「设置」和斟酌并排、停笔 2 秒内去改（能不能这样造没有试过）。锁住这条路要容器解析不到而身份令牌还在时才走到（读代码推的），什么操作会这样也要试；造不出来就记未验证。
    - 换 Apple 账号前有没存进去的改动（同样不好造，原因同上）：换完以后「外部文稿」里有一份，弹一次「已另存未保存的更改」（有没能另存的，标题是「无法另存全部更改」，2026-12-17 早上改），说明里写着是哪一篇；原账号 iCloud 里的原件、新账号里同名的文件都没有被换号前的字改写。退出 iCloud、关掉 iCloud 云盘读代码推的也走这一条（身份令牌变了），不是上面的锁住，看实际是哪一种。换号后这个提示和「已关闭设置与收藏同步」可能接连弹，两个都要弹得出来、点得掉。
  - 第 2 件（`713c581` 做完；模拟器上只有模型测试。提示框、设置页里的提示框在界面上都没有看过，截图和用词待作者定）：
    - 一篇文稿有冲突没处理、改动存不进原文件、原件在别处被删了还有改动、iCloud 用不了时锁住了，分别去删除、改名、移动它或它所在的文件夹，关 iCloud 云盘也试一次：提示框的说明按原因说（有冲突的不说成存不进），下面有「打开文稿」和「好」。原件被删、iCloud 用不了那两种的说明是「……请打开文稿，轻点“另存副本”或“关闭标签页”。」（3E-6 补，措辞待作者定）。造法：存不进可以在「文件」App 里把原件锁定以后再改几个字；冲突、被删要另一台设备或在「文件」App 里改、删（冲突要本机有没存的字时才有）；iCloud 那一种同第 1 件，不好造，造不出来就记未验证。
    - 点「打开文稿」：开在当前窗口别的标签页上的，切过去；没开着的，当前页是空的起始页（刚打开 App、新开的标签页、关掉所有标签页以后的那一页，停在起始页、不能后退）就在这一页打开，标签页不多一个；当前页是文稿，或者是开过的文稿被删以后换回来的起始页（能后退），新开一个标签页，原来的当前页不动（3E-6 补，`b41ae7e`，作者 2026-12-17 定，和从文件列表打开时一样）。开在 iPad 另一个窗口里的，在这个窗口打开（这个窗口当前页是空的起始页就在这一页，否则新开一页），两边是同一篇（一边打字另一边跟着变），没存的字、横幅、冲突提示都在。从窄屏的文件面板里操作被挡下，点了以后文件面板收到最低一档，看得到那一篇；在空的起始页上就地打开时，换页的动画看一眼。横屏手机上从浮层边栏操作被挡下，点了以后边栏收不收起也看一眼（读代码推的：只有会话已经不在了、按平常打开的那一种会收）。
    - 另存副本以后（3E-6 补，`0935541`，作者 2026-12-16 定）：原件在别处被删、iCloud 用不了时锁住的文稿，点横幅上的「另存副本」（轻提示「已另存为…」）以后，删除、改名、移动它所在的文件夹，拷贝、共享，关 iCloud 云盘都不再被它挡下（删、移文件夹时这一页直接关掉，「外部文稿」里的副本还在）；从标签栏、标签页总览关它，同标签换文稿、前进后退，都不弹补救框，直接关掉，不进「最近关闭」；换 Apple 账号时不再另存一份，提示里也不写它。没点「另存副本」的照旧挡、照旧问。「另存副本」点两次，「外部文稿」里有两份。另存以后要是又改了字，又挡、又问（断开以后编辑区不能打字，界面上怎么改得动没有查过，碰得上就看一眼）。造法同上一条（iCloud 那一种不好造，造不出来就记未验证）。
    - 在设置页里关 iCloud 云盘被挡下：提示框弹在设置页上；点「打开文稿」，提示框和设置页一起收起、切到那一篇，界面不卡、不留一层灰，iPhone 竖屏、横屏和 iPad 各看一次（模拟器没登录 Apple 账号，开关是灰的，走不到）。
  - 第 3 件（`e3a3f25` 做完；模拟器上只有模型测试，托管文稿页的那条量了网页视图是不是同一个、页面有没有重新加载，界面上没有看过）：
    - 在「文件」App 里把开着的文稿改名、挪到别的文件夹（iPad 上和斟酌并排最好看，iPhone 上改完切回斟酌看），编辑、并排、仅预览三种方式各看一遍：改名、挪动的那一下文稿页不闪，预览不重新加载、阅读位置不动，跨目录以后相对路径的图片照常显示，标签页标题跟着换成新名字；挪出斟酌的文件夹，标签页留在原页、显示「已在别处被删除」横幅，没存的字还在；原地打开的外部文稿改名、挪走同样看一遍；iCloud 里的文稿也试一次。斟酌在后台时系统什么时候把移动通知交给 App 没有查过，切回来那一下闪不闪也看一眼。
    - 改名、挪动以后马上在新名字上又打开它（3E-6 补，`8ad3543`，作者 2026-12-17 定；模拟器上只有模型测试，界面上没有看过）：iPad 上开两个斟酌窗口，一个窗口开着这篇、打几个字，在「文件」App 里改名以后马上在另一个窗口的文件列表里点新名字；iPhone 上开着这篇时改名，切回斟酌马上从文件列表点新名字（默认开新标签页，设成「替换当前标签页」时也试一次）。两边显示的是同一篇：一边打字另一边跟着变，没存的字都在；原来那一页的标题随后也换成新名字，两边打的字都还在、存进了改名以后的文件，「文件」App 里没有冒出旧名字的文件，也没有两份。从文件列表新开的那一页不会切到原来那一页，同一个窗口里会有两个标签页开着同一篇（读代码看到的，没改）。真机上斟酌多半一瞬间就迁完了，这一小段多半碰不上；碰不上时就是平常的打开，同样看一眼不丢字、不重复。
    - 改名以后马上又挪走（3E-6 补，`05b7e53`，作者 2026-12-17 定；模拟器上只有模型测试，界面上没有看过）：开着一篇、打几个字，在「文件」App 里改名以后马上再把它挪到别的文件夹（工作区里文件多、扫描慢时更容易赶在斟酌处理完第一次之前；iPad 上和斟酌并排最好做），再试一次改名以后马上改回原名：标签页不出「已在别处被删除」横幅，最后标题换成最终的名字，打的字都在、存进最终位置的文件，「文件」App 里没有冒出中间那个名字的文件，也没有两份。改名以后马上挪出斟酌的文件夹、挪进「最近删除」：照旧显示「已在别处被删除」横幅，字还在。原地打开的外部文稿连着搬两次没改（读代码推的：可能判成已删除，或者停在中间那个名字上），碰上就记下来。真机上斟酌多半一瞬间就处理完了第一次，碰不上时就是两次平常的改名、移动，同样看一眼不出横幅、不丢字。
  - 第 4 件（`0b4ee7a` 做完；模拟器上只有模型测试。起始页的灰色、图标、轻提示在界面上都没有看过，截图和用词待作者定）：
    - 在「文件」App 或另一台设备上删掉一篇收藏的文稿（本地工作区里的、iCloud 里的各一篇，再删一个收藏的文件夹），回到斟酌：起始页这几条变灰（名称、图标、星标都是次要颜色；图标不另画，灰着的都画成文稿的图标，收藏的文件夹也是），点了轻提示「找不到“X”。它可能已被移动或删除。」（iCloud 里的是「找不到“X”。它可能尚未从iCloud同步，或已被删除。」），不开标签页；长按只有「从个人收藏中移除」，移除以后另一台设备上也没有了。退出 App 再打开，仍是灰的、没有被清掉。
    - 第二台设备打开「同步设置与个人收藏」：第一台设备的 iCloud 收藏马上都出现在起始页上，文件还没同步下来的灰着，下来以后自己变正常；第一台设备上文件名大小写和云端记录不一样的那种（比如在第一台设备上只改了大小写）下来以后也变正常，不会一直灰着。在第二台设备上加一条收藏，第一台设备的收藏一条不少。
    - 冷启动、iCloud 连接中时 iCloud 收藏照常显示、不先闪一下灰，点了提示正在连接；连接好以后找得到的照常、找不到的才变灰。
    - 让 iCloud 用不了（容器解析不到而 Apple 账号还在，什么操作会这样没有查过；退出 iCloud 读代码推的走的是换账号那条路，会清掉本机的 iCloud 收藏）：iCloud 收藏留着、灰着，图标照常是文稿的图标（不另画），点了提示「iCloud不可用，无法打开“X”。」。这时开着「同步设置与个人收藏」长按移除一条（3E-6 补，`514aeb3`，作者 2026-12-17 定；模拟器上只有模型测试）：另一台设备上这一条随后也没有了，iCloud 恢复以后它不回来。用不了的这段时间里另一台设备新收藏的、取消收藏的，在这台设备上移除一条以后照样在、照样没有，不被这台设备盖掉；这时只收藏、取消收藏本机工作区里的文稿，另一台设备的 iCloud 收藏一条不少；这时关掉「使用iCloud云盘」，另一台设备的 iCloud 收藏也一条不少。iCloud 连接中（刚打开 App 的那一小段）移除的照旧会回来（读代码看到的，没改）。造不出用不了就记未验证。
    - 深色模式下灰色看得清；旁白在灰着的那几行读出「找不到」「iCloud不可用」。
  - 第 5 件（`5e3d3a3` 做完；模拟器上只有模型测试。模拟器没登录 Apple 账号，「使用iCloud云盘」开关是灰的，提示框在界面上没有看过，截图和用词待作者定）：
    - 用 iCloud 云盘里还没有「斟酌笔记」的账号，在设置里打开「使用iCloud云盘」：容器接好以后在设置页上弹「iCloud云盘中尚无“斟酌笔记”」，弹法和「同步设置与个人收藏」的那个框一样，按钮「等待同步」「新建“斟酌笔记”」「取消」。选「新建“斟酌笔记”」：「iCloud云盘 › 斟酌」里多一个空的「斟酌笔记」，文件面板里 iCloud 那一节和它展开；选「等待同步」：开关开着、不建，默认新建位置选 iCloud 时新文稿落在 iCloud 根目录；选「取消」：开关退回关闭（设置页上短暂显示「正在移除本地副本…」），云端的东西不动。打开开关以后马上收起了设置的，提示框弹在主界面上。iPhone 竖屏、横屏和 iPad 各看一次，深色也看一眼。
    - 第二台设备（第一台已经建过「斟酌笔记」）打开开关：还没同步过来时会问，选「等待同步」，那边的「斟酌笔记」同步过来以后不出现「斟酌笔记 2」，也不再问；打开时已经看得到的，不问。
    - 在「文件」App 里删掉「斟酌笔记」以后切后台再回来、退出 App 再打开，它都不会自己回来，也不问；关掉开关再打开会再问；提示框开着时退出 App，下次打开不问。
    - 首次安装时云端已经有文稿、自动打开的，不问也不建。
    - 提示框开着时去「设置」App 换 Apple 账号再回来：提示框还在，点「新建」按新账号的容器建（读代码推的，未验证）。
  - 第 6 件（`31b3608` 做完；模拟器上只有模型测试。提示框在界面上没有看过，模拟器上要临时改代码才弹得出来，截图和用词待作者定）：用「打开文件夹…」从手上有的几个位置各挂一个文件夹（「我的iPhone」里别的 App 的文件夹、第三方文件提供器、外接存储或服务器，有哪个试哪个；把文件夹拖进文件面板、在「文件」App 里用斟酌打开文件夹也各试一次）：挂得上、退出再打开还在的，说明那里做得出书签；挂不上的，记下是哪个位置，提示框应是标题「无法打开文件夹」、说明「斟酌无法记住“文件夹名”的位置。」、按钮「好」，文件面板里不多出这一行。有外部文件夹在等重新授权时，点那一行的「重新选择…」选这样的位置：同样的提示，那一行仍是「暂时无法访问这个文件夹」。改之前碰上做不出书签，文件夹这次运行里能用，之后会悄悄从列表里掉；改之后挂不上，单篇文稿还能用「打开文件…」打开（下次启动这一篇要重新授权）。提示框在 iPhone 竖屏、横屏和 iPad 上各看一眼，深色也看一眼。
  - 补救框、横幅的用词（2026-12-17 早上作者定，`96fab1c`；模拟器上只有模型测试，界面上没有看过，待截图）：关标签页时让补救框各弹一次：存不进（在「文件」App 里把原件锁定以后再改几个字）、有冲突（另一台设备改过、本机也有没存的字；本机没有没存的字再来一次）、原件已删（在「文件」App 里删掉开着、有没存的字的文稿）。看标题、说明、按钮：另存一份的按钮都叫「另存副本」，点了「外部文稿」里有一份、标签页关掉；没有更改的冲突只有「稍后解决」「取消」，点「稍后解决」离开，各个版本都留着。「已在别处被删除」「已在别处被修改」两个横幅的说明各看一遍。iPhone 竖屏、横屏和 iPad 上看折行，深色也看一眼。
  - 外部文件夹整个「我的iPhone」那一行的名字（3E-6 补，`2192aaa`，2026-12-17 早上作者定；模拟器上只有模型测试，界面上没有看过，待截图）：原来挂着的那一行（2026-12-16 挂的）退出 App 再打开、切后台再回来，仍叫「本地文件」，里面的文稿、开着的标签页、收藏照常。对着它再用「打开文件夹…」选一次「我的iPhone」：这一行改叫「我的iPhone」，不多出一行，开着的标签页、收藏、最近打开跟着走，不弹提示。或者「从列表中移除」以后重新打开：叫「我的iPhone」（指着它的收藏、最近打开在移除时清掉）。看文件面板「我的iPhone」那一节里这一行也叫「我的iPhone」的样子，会不会让人看不明白；地址栏显示「iPhone/我的iPhone/…」，照着输入能打开。iPhone 竖屏、横屏各看一次；iPad 上挂整个「我的iPad」，那一行叫「我的iPad」。
- [ ] 归档正式 `.ipa`，解包确认不含 `samples/`、`demo.html`、`THIRD-PARTY-NOTICES.md`（阶段 4 后另确认 `dist/` 仅含白名单文件）。
