# 斟酌（MDMdE）审计汇总与分阶段修复重构计划

2026-12-15。基线版本：`v0.3.2`（构建 36，提交 `09b1d1d`；源码与修复提交 `1ab628a` 相同）。

本文件把仓库既有的两份历史审计与两份外部独立交叉复核统合为单一行动清单，供后续新对话按阶段小步推进：

- 历史文档（本文件入库后已删除，原文可在 git 历史中查阅：`git log -p -- docs/audit-v0.1.9.md docs/audit-v0.3.2-35.md`）：
  - `docs/audit-v0.1.9.md`（2026-12-10/11，构建 13 `7840fce`；另：更早的 `audit-v0.1.3.md`、`audit-legal-v0.1.3.md`、`audit-v0.1.9-bars.md` 已按同样惯例删除，原文见 git 历史）
  - `docs/audit-v0.3.2-35.md`（2026-12-15，构建 35 `f22f4d6` → `1ab628a` 修复记录）
- 2026-12-15 针对 `1ab628a` / `09b1d1d` 的两份独立交叉复核（已全部对照仓库源码逐项核实）：
  - 静态推导复核（纯代码分析 + Node 局部实验）
  - 实测对照复核（iOS 27.2 模拟器构建 35 vs 构建 36 对照试验、Playwright WebKit 锚点实测与 4 条 iPhone UI 抽测）
- 2026-12-15 补充核查的两条 2026-12-13（`508cd67`）历史界面回归遗留项：
  - iPad 边栏 `testRenameRightAfterCreateKeepsLatestText` 的 `UICollectionView` 崩溃（**未解决**，2026-12-15 `v0.3.2 (35)` 在 `iPad Pro 13-inch (M5)` 仍复现，已纳入 **阶段 1E**）
  - iPhone 顶栏收起态小胶囊下沿点按区 `testScrollChromeRestoresAfterRotationAndForeground`（竖屏已在 `13e922d` 修复；横屏按几何计算仍溢出 3pt 且构建 36 未重跑，已纳入 **阶段 2B**）

---

## 一、总体结论与工程认识

### 1. 现状判定

1. **撤回 `v0.3.2-35` 审计「P0（6/6）全部修复」的结论。** 当前存在 **3 项 P0 级问题**（构建 36 上 2 条静默丢失未保存输入的路径 + 1 条 iPad 边栏新建后改名的 `UICollectionView` 批量更新 `SIGABRT` 崩溃）与 **5 条实锤的 P1 并发/状态缺陷**（多数已在模拟器上通过对照用例或崩溃日志复现）。
2. **不要整批回退 `1ab628a`。** 该提交里的大量修复确实有效，整批回退会重新引入已验证的旧问题（见下方「已确认有效的基线」）。
3. **12-14 旧审计补丁无需再打。** `ICloudSyncService.swift:836` 起的 `ensureDownloaded` 已每次 `freshURL(...)` 清缓存；`AppModel.swift:1034` 起已保留未解析云端收藏并在初扫完成后给予 300 秒宽限。
4. **文档勘误（原 `audit-v0.3.2-35.md:52`）。** `scripts/third-party-notices.mjs` 仅导出函数、未处理 `--check` 参数；实际校验是在 `spikes/02-preview-web/build.mjs` 中调用执行的（82 组件通过），12 项测试仅属于 `scripts/cla.test.mjs`。

### 2. 为什么会频繁引入回归（根因复盘）

对比当前仓库体量（`09b1d1d`）：

- **编辑器层**（`App/Sources/Editor/`，按 ADR-012 模块化拆分）：13 个文件合计约 4,437 行，单模块大多 60–245 行。本轮修复后几乎未引入恶性回归。
- **状态层**（`App/Sources/Model/`）：合计 11,393 行，三个文件占 84%：
  - `App/Sources/Model/AppModel.swift`：**4,126 行**（混合值类型、`SharedAppStore`、`WindowModel`、导航、搜索替换、弹窗互斥、外部移动恢复）
  - `App/Sources/Model/WorkspaceStore.swift`：**3,657 行**
  - `App/Sources/Model/DocumentSession.swift`：**1,831 行**（混合 `DocumentSession` 与 `DocumentSessionPool`）
  - 其余：`ICloudSyncService.swift`（1,004 行）、`CloudPreferencesSync.swift`（391 行）、`MarkdownDocument.swift`（384 行）

本轮交叉复核抓出的 **7 项 P0/P1 中有 6 项在状态层**，根因排序如下：

1. **主因：隐式状态机 + 超大文件耦合。** 多个松散的布尔位/可选属性共同表达生命周期（如 `hasExternalConflict`、`wasDeletedRemotely`、`savingTask`、`hasReceivedInitialCloudState`、`pendingInitialFavorites`），跨几百行靠副作用而非返回值或显式事务通信。修 A 处时极易漏看 B 处依赖的同一不变量。
2. **重要放大因素：单次超大提交 + 缺少交错时序测试。** `1ab628a` 单次提交跨全栈修 40+ 项，条目间副作用互相撞击（如 P0-3 与 P0-4 合用丢稿、P0-2 补存与 `revert` 叠加放大）。原有 207 + 82 项单测全绿，但偏重单步正常路径，未覆盖「脏写时改时间戳」「保存中途切标签」「首轮同步前改收藏再换号」等交错状态转移。
3. **次因（工程卫生债）：正式构建直接依赖冻结实验目录。** `project.yml:42-56` 将 `spikes/02-preview-web/dist` 整目录打进 App，再靠 `postBuildScripts` 黑名单 `rm -rf` 删掉 `samples`、`demo.html`、`THIRD-PARTY-NOTICES.md`。它不是本轮 6 项状态层 P0/P1 回归的主因，但会导致黑名单清理脆弱、源码与产物漂移、跨层联调割裂以及与 `AGENTS.md` 冻结约定冲突；必须在接入阶段 1 语言服务（实验 03）之前清理。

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
2. **遵守已拍板决策**：Q1–Q3 已由作者于 2026-12-15 拍板（见下表），直接照做。后续**仅当**出现未拍板的可见尺寸/设计改动（例如阶段 2B 横屏顶栏收起态修复若无法靠不改视觉尺寸的热区夹紧解决，需要调高顶栏或移动胶囊）或阶段 1E 只能靠测试加等待绕开时，先回来向作者说明确认。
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
| Q3 | 阶段 3C | `WorkspaceStore.swift`（3,657 行）拆分时机 | **立即拆**：完成 3A/3B 后紧接着执行 3C，按现有 `// MARK:` 边界拆完 |

---

## 三、总览进度表

| 状态 | 阶段 | 目标 | 预计提交数 | 对应提交 / 验证备注 |
| :---: | --- | --- | :---: | --- |
| [ ] | **1A** | `DocumentSession` 重载判别、保存串行化与关闭冲突拦截（P0×1 + P1×2） | 1 | — |
| [ ] | **1B** | 远端删除/移出离开保护与异步导航事务绑定（P0×1 + P1×1） | 1 | — |
| [ ] | **1C** | `CloudPreferencesSync` 显式阶段枚举与换号清理（P1×1） | 1 | — |
| [ ] | **1D** | 文件名与附件文件夹校验恢复 ZWJ/Cf 支持（P1/P2×1） | 1 | — |
| [ ] | **1E** | iPad 边栏文件树新建后改名 `UICollectionView` 崩溃（P0×1） | 1 | — |
| [ ] | **2A** | 预览标题锚点去重隔离与 Mermaid 主题切换并发修复 | 1 | — |
| [ ] | **2B** | 编辑器/界面/文件入口 P2 残留与横屏小胶囊点按区修复 | 1 | Q1 已定 |
| [ ] | **2C** | 脚手架脚本、Exhibit B 误报、`--check` 入口与测试有效性修复 | 1 | Q2 已定 |
| [ ] | **3A** | 重构拆分 `DocumentSession.swift`（1,831 行） | 1 | — |
| [ ] | **3B** | 重构拆分 `AppModel.swift`（4,126 行） | 1–2 | — |
| [ ] | **3C** | 重构拆分 `WorkspaceStore.swift`（3,657 行） | 1 | Q3 已定：3B 后立即拆 |
| [ ] | **4** | 将预览前端从 `spikes/02-preview-web` 迁入 `Web/Preview/` 并改白名单输出 | 1–2 | — |

> **建议发布节奏**：完成 **阶段 1（1A–1E）** 后即可打包下一版 TestFlight（构建 37）止血；随后推进阶段 2–4。

---

## 四、分阶段详细计划

### 阶段 1：数据安全止血与显式状态机（P0 / P1）

#### 1A. `DocumentSession`：重载判别、保存串行化与关闭冲突拦截

- **问题 1（P0，新引入）**：外部仅修改文件时间戳、内容未变时，保存直接清掉用户输入并抹掉编辑器保留的尾空行。
  - 位置：`App/Sources/Model/DocumentSession.swift:810-827`、`1054-1085`、`673-676`、`1404-1406`；`App/Sources/Model/MarkdownDocument.swift:245-251`。
  - 根因：磁盘文本与编码等于 `document.lastSavedContents` 时，`handleExternalReload` 直接 `return`；外层 `checkDiskForChanges` 仅判断 `!hasExternalConflict` 就执行 `document.revert(toContentsOf:)` + `applyReloadedContents(decoded)`，清掉脏标记与未保存文字，`flushSaveIfNeeded` 随后返回 `true`。此外，落盘记录修改时间用 `resourceValues(.contentModificationDateKey)`，比较时用 `FileManager.attributesOfItem[.modificationDate]`，两处口径不一致（若真机精度有差会在每次自动保存触发）。
  - 改法：
    1. 让 `handleExternalReload` 返回显式枚举 `DiskReloadResult`（`.unchanged` / `.reloaded` / `.conflict`），不再靠副作用布尔位传意。
    2. `checkDiskForChanges` 仅在 `.reloaded` 时同步刷新 `UIDocument`（调用 `revert` 并检查返回值），且异步返回后复核 `textRevision` 与 `isClosed` / `wasDeletedRemotely`，避免异步期间新打的字被旧快照盖掉。
    3. `.unchanged` 时**严禁**调用 `revert` 或 `applyReloadedContents`，仅更新 `knownDiskModificationDate = diskDate`（必要且无未保存改动时才同步 `document.fileModificationDate`）。
    4. 统一修改时间读取辅助函数（全部清缓存后读 `resourceValues(.contentModificationDateKey)`，或两者保持同一 API）。
- **问题 2（P1，新引入）**：`flushSaveIfNeeded` 多个等待者唤醒后会并发发起重复保存并提前清空 `savingTask`。
  - 位置：`App/Sources/Model/DocumentSession.swift:658-694`。
  - 根因：多个调用者在 `await existing.value` 同时恢复后，未重新检查 `savingTask`，各自创建新 `Task` 覆盖 `savingTask`，先完成者的 `defer { self.savingTask = nil }` 会在后一笔仍在写盘时把引用置空，导致依赖 `savingTask == nil` 的 `checkExternalModification` 误判。
  - 改法：将 `if let existing = savingTask` 改为 `while let existing = savingTask`（附上限保护，例如最多等待/补存 8 轮防活锁），由单一循环串行发起补存；给每笔保存任务绑定唯一 `UUID`（或比较任务身份），`defer` 仅在仍是当前任务时清空 `savingTask`。
- **问题 3（P1，违反 ADR）**：有未解决冲突但本机无未保存改动时，关闭 iCloud 云盘开关未被阻断。
  - 位置：`App/Sources/Model/DocumentSession.swift:658-668`、`729-746`、`1691-1709`；约定见 `docs/decisions.md:590`。
  - 根因：`flushSaveIfNeeded` 第 667 行 `guard isLoaded, !isClosed, hasPendingChanges else { return true }` 位于 `!document.isWriteBlocked` 检查之前，干净但 `hasExternalConflict == true` 的会话在 `saveAndCloseDocument()` 时直接返回 `true` 并关闭，导致 `disableICloudDrive` 继续回收本地副本。
  - 改法：在 `saveAndCloseDocument()`（以及 `closeSessions(under:)` 视需要）中、进入 `document.close()` 之前显式检查 `!hasExternalConflict`（有未解决冲突返回 `false`）；注意确认不会影响显式放弃路径 `discardAndCloseDocument()`。
- **回归测试**（写入 `App/Tests/DocumentSessionTests.swift` 与 `App/Tests/ICloudSyncTests.swift`）：
  1. `testTouchWhileDirtyPreservesEdits`：打开文稿 → 编辑为 `"新输入。"` → `setAttributes([.modificationDate: Date().addingTimeInterval(5)])` → `flushSaveIfNeeded()` 返回 `true`、`currentText == "新输入。"`、磁盘内容为 `"新输入。\n"`。
  2. `testTouchWhileCleanPreservesTrailingBlankLine`：打开并保存后在编辑器保留文末双换行 → 外部仅更新 `modificationDate` → 检查外部修改/保存后编辑器尾空行仍在。
  3. `testConcurrentFlushWhileSavingSerializesFollowUp`：编辑 `"第一版"` → 在 `document.textProvider` 首次取快照时改为 `"第二版"` 并记录快照序列 → 4 个并发 `Task { await session.flushSaveIfNeeded() }` 全部返回 `true` → 磁盘最终为 `"第二版\n"`，且快照序列为 `["第一版", "第二版"]`（无重复并发补存；若调度偶发，同时断言 `savingTask` 不会被提前置空）。
  4. `testDisableICloudDriveBlockedByCleanConflict`：打开 `iCloud:笔记.md`（无本地未保存改动）→ 置 `session.hasExternalConflict = true` → `shared.disableICloudDrive()` 返回非空错误且 `session.isClosed == false`。

#### 1B. `AppModel`：远端删除/移出离开保护与异步导航事务绑定

- **问题 1（P0，P0-3 与 P0-4 合用暴露）**：文稿被移出工作区或外部删除后，普通关页、返回或同标签换文稿无提示直接丢弃未保存输入。
  - 位置：`App/Sources/Model/AppModel.swift:897-917`、`2460-2504`、`2534-2540`；`App/Sources/Model/DocumentSession.swift:1763-1799`。
  - 根因：`leaveCurrentDocumentIfNeeded` 与 `closeAfterSavingStandaloneTabs` 都因 `!session.wasDeletedRemotely` 直接放行；最后一个引用离开后 `pruneUnused` → `closeAndRemove` 看到 `wasDeletedRemotely` 立即调用 `discardAndCloseDocument()` 销毁会话。
  - 改法：
    1. 在 `leaveCurrentDocumentIfNeeded` 与 `closeAfterSavingStandaloneTabs` 中，当最后一个引用即将离开且 `session.wasDeletedRemotely`：
       - 若存在未保存改动（`hasPendingChanges`）：**不要跳过，也不要尝试写回旧路径**，直接弹出 `pendingUnsavedClose`（提供另存副本到「外部文稿」、明确放弃改动、取消），另存成功前保留会话。
       - 若无未保存改动：直接放行并正常清理。
    2. 保留删除横幅上显式点击「关闭」按钮的直接放弃语义（核对 `resolveUnsavedClose` 对 `wasDeletedRemotely` 的另存与放弃分支）。
    3. 补查 `closeSessions(under:)`（`DocumentSession.swift:1699`）在移动/改名/关云盘时对 `wasDeletedRemotely && hasPendingChanges` 的处理是否同样应阻断或走另存提示。
- **问题 2（P1，新引入）**：异步保存离开期间新开或切换标签页，保存完成后误改写新标签页。
  - 位置：`App/Sources/Model/AppModel.swift:2193-2206`、`2227-2245`（及前进/返回全部调用点）、`2460-2490`、`2712-2722`。
  - 根因：`leaveCurrentDocumentIfNeeded` 进入保存前记录了 `tabID`，但完成闭包 `navigate: () -> Void` 无参数，各调用点内部直接通过保存结束后的 `self.currentIndex` 改写标签页。
  - 改法：收紧 `leaveCurrentDocumentIfNeeded` 签名，显式绑定 `(sourceTabID: UUID, expectedDocument: String)`；保存完成后（含 `retry`）通过 `tabs.firstIndex(where: { $0.id == sourceTabID })` 定位源标签页并核对 `tabs[idx].documentPath == expectedDocument`（以及 `sourceTabID` 未被关闭）；若来源已失效（用户已切走该标签内容或关掉该标签），直接取消导航；将 `idx`（或 `sourceTabID`）传给 `navigate` 闭包，彻底消除闭包内对 `self.currentIndex` 的直接写入。
- **回归测试**（写入 `App/Tests/DocumentSessionTests.swift`）：
  1. `testLeaveAfterMovingOutPromptsInsteadOfDiscarding`：打开 A、修改为 `"未保存的内容。"` → 外部将 A 移出工作区并调用 `handleExternalDocumentMove` → 同标签调用 `openFile(B)` → 等待后 `session.isClosed == false`、`currentDocument == A`、`pendingUnsavedClose != nil`，且旧路径未被写回复活；同时补测「无改动时可直接离开」与「普通关闭标签页 `closeTab` 同样拦截」。
  2. `testSwitchTabDuringSaveDoesNotOverwriteNewTab`：打开 A、修改 `"新输入。"` → 调用 `openFile(B)`（触发异步保存）→ 立即 `newTab(page: .document(C), animated: false)` → 等 `isSavingBeforeClose` 结束 → 当前标签页仍为 C，第一个标签页更新为 B（A 不再覆写 C）。

#### 1C. `CloudPreferencesSync`：显式阶段枚举与换号清理

- **问题（P1）**：首次同步等待期修改收藏会被旧快照覆写；切换 Apple ID 后旧账号待补种收藏会写入新账号。
  - 位置：`App/Sources/Model/CloudPreferencesSync.swift:174-200`、`241-273`、`276-325`；`App/Sources/Model/AppModel.swift:442-447`、`1066-1088`。
  - 根因：
    1. 本地 KVS 缓存全空开启同步时，将当时收藏 A 存入 `pendingInitialFavorites`；首轮同步前用户改为 B，`pushICloudFavoritesIfNeeded` 未检查 `hasReceivedInitialCloudState`，直接写盘 B 却未更新 `pendingInitialFavorites`；随后收到只含偏好键的 `InitialSyncChange`（`changedKeys` 不含收藏键，`shouldCheckFavs == false` 导致 `remoteFavs == nil`），`else if` 分支又把旧快照 A 写回云端覆盖 B。
    2. `handleExternalChange` 处理 `NSUbiquitousKeyValueStoreAccountChange` 时未清空 `pendingInitialFavorites` 与 `pendingInitialSeedPreferences`，随后新账号的 `InitialSyncChange` 会把旧账号暂存写入新账号。
  - 改法：
    1. 将 `isEnabled`、`hasReceivedInitialCloudState`、`pendingInitialSeedPreferences`、`pendingInitialFavorites`、`remoteCanonicalFavorites` 收敛为显式同步阶段枚举（例如 `.disabled` / `.awaitingInitialSync(pendingPreferences: SyncedPreferencesPayload?, pendingFavorites: [String]?)` / `.active(remoteCanonicalFavorites: [String]?)`）。
    2. `.awaitingInitialSync` 期间：`pushPreferencesIfNeeded` 与 `pushICloudFavoritesIfNeeded` **不得提前写盘**，只更新待合并状态（保留最新本地改动）。
    3. 收到 `InitialSyncChange` 时，不要因 `changedKeys` 未列出收藏键就把 `remoteFavs` 当成 `nil`——改为读取完整的 `cloudStore` 相关键（区分「通知未列出该键」与「云端确实无该键」），以云端值与当前最新本地收藏做并集，再切入 `.active` 并推送。
    4. 收到 `AccountChange` 时，一键重置整个阶段（清空所有 `pending*`、基线与 `remoteCanonicalFavorites`，切回 `.awaitingInitialSync(nil, nil)` 或 `.disabled`），丢弃旧账号暂存。
    5. 同步检查偏好推送在 `.awaitingInitialSync` 期间的同类问题（更新 `pendingPreferences` 并保留非默认改动）。
- **回归测试**（写入 `App/Tests/ICloudSyncTests.swift`）：
  1. `testEditFavoritesBeforeInitialSyncNotOverwritten`：空 `InMemoryCloudKVStore`、本地收藏 `[A]` 开启同步 → 改收藏为 `[B]`，断言 KVS 尚未提前写入（`nil`）→ 发送只含 `themeRaw` 键的 `InitialSyncChange` → 断言 KVS 最终为 `[B]`（未被旧快照 `[A]` 覆盖）。补测云端同时存在 `[C]` 时合并为 `[B, C]` 并集。
  2. `testAccountChangeDropsPendingInitialSeed`：空 KVS 下 `setEnabled(true, ..., currentCanonicalFavorites: ["A/旧账号.md"])` → 发送 `AccountChange`（`changedKeys: []`）→ 再发送 `InitialSyncChange`（`changedKeys: []`）→ 断言 KVS 中收藏键仍为 `nil`（旧账号收藏与偏好均未写入新账号）。

#### 1D. 文件名与附件文件夹校验恢复 ZWJ / Cf 支持

- **问题（P1/P2，新引入）**：`CharacterSet.controlCharacters` 在 Foundation 中包含 Unicode 一般类别 Cc **和 Cf**，误拦 `U+200D`（ZWJ）、`U+200C`（ZWNJ）、`U+00AD`（软连字符），导致含 `👨‍💻`、`🏳️‍🌈` 等组合表情或波斯文/印地文零宽字符的文件名/附件文件夹名被拒，已有此类附件目录配置静默退回 `assets`。
- 位置：`Packages/MarkdownCore/Sources/MarkdownCore/FileTreeRules.swift:161-170`；`Packages/MarkdownCore/Sources/MarkdownCore/AssetFolderRules.swift:37-49`。
- 改法：
  1. 在 `MarkdownCore` 中抽一个内部小辅助（如 `containsDisallowedControlScalar`），仅拦截 Cc 控制字符（`scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)`）以及 `CharacterSet.newlines`。
  2. 同步核对全仓是否还有其他 `CharacterSet.controlCharacters` 用于文件名校验。
- 回归测试（写入 `Packages/MarkdownCore/Tests/`）：覆盖 `👨‍💻周报.md`、`🏳️‍🌈.md`、含 `U+200C` 的名字与附件目录名通过；`\0`、`\u{0007}`、`\u{001F}`、`\u{007F}`、`\u{0085}`、`\u{009F}`、`\n`、`\r`、`\u{2028}` 仍被拒绝。

#### 1E. iPad 边栏文件树新建后改名 `UICollectionView` 崩溃

- **问题（P0，崩溃 `SIGABRT`，历史遗留未解决）**：iPad 模拟器运行 `MDMdEUITests/MDMdERegressionTests/testRenameRightAfterCreateKeepsLatestText` 时频繁崩溃（`508cd67` 上 3 次崩 2 次；2026-12-15 07:10 / 07:23 在 `v0.3.2 (35)` 的 `iPad Pro 13-inch (M5)` 上又发生 2 次；2026-12-15 升级 Xcode 27.3 后在 `iPad Pro 13-inch (M5)`（iOS 27.3 / 24C64）上连跑 5 轮 **5/5 必现崩溃**）。
  - 崩溃报告（本机）：`~/Library/Logs/DiagnosticReports/MDMdE-2026-12-13-180047.ips`、`MDMdE-2026-12-13-182812.ips`（`v0.2.11 (28)`）、`MDMdE-2026-12-15-071011.ips`、`MDMdE-2026-12-15-072304.ips`（`v0.3.2 (35)`），以及 2026-12-15 iOS 27.3（24C64）的 `MDMdE-2026-12-15-144150.ips`–`144501.ips`（共 5 份，独立包标识 `io.github.mr-drinking.mdmde.probe`）。
  - 调用栈：`-[UICollectionView _Bug_Detected_In_Client_Of_UICollectionView_Invalid_Number_Of_Items_In_Section:]` ← `UpdateCoalescingCollectionView.performBatchUpdates` ← `UICollectionViewListCoordinatorBase.update(_:to:transaction:performDiff:)` ← `ViewGraphHostUpdate.dispatchImmediately`（27.3 复测 5 份报告前段调用栈一致）。
  - 注：构建 35 → 36（`1ab628a`）未改动 `refreshFileIndex` / `applyScanSnapshot` 与列表树结构；此前 Codex 复核仅跑了 iPhone 13 mini，未覆盖 iPad。
  - **2026-12-15 iOS 27.3 实测线索**：5 轮崩溃的时间戳全部紧跟在用例末尾清理阶段**两次点击「删除」（左滑删除 → 弹窗确认）后约 0.6 秒的 `Tear Down` 处**，而非改名步骤本身；排查 1E 时需重点核查左滑删除的回调与批量更新路径。
- **重点排查位置与代码线索（待结合上述删除触发点定位根因）**：
  1. `App/Sources/UI/FileTreeView.swift:51-125`、`250-418`：`List(selection:)`（`.listStyle(.sidebar)`）下嵌套 `Section` → `ForEach` → `DisclosureGroup` → 递归 `TreeRowsView` → `ForEach`，且行视图又额外挂了 `.id(path)`（`RootWorkspaceRow` 外层 `ForEach` 用 `WorkspaceRecord.id`（`UUID`），内层又 `.id(path)`；`FileTreeFileRow` 同时挂了 `id: \.self`、`.tag(Optional(path))` 与 `.id(path)`）。
  2. `App/Sources/Model/AppModel.swift:3440-3452` 与 `App/Sources/Model/WorkspaceStore.swift:2018-2073`：改名由左滑 `.swipeActions` 触发，完成后 `refreshFileIndex()` 在 `await Task.detached` 之前先调 `syncAppDocumentsAndCombineWorkspaces`（可能先改 `workspaces`），挂起后又在 `applyScanSnapshot` 中逐个写 8 个 `@Observable` 属性，紧接着 `broadcastPathRewrite` 再改 `currentDocument` / `favorites` / `recent` / `expanded`。iPad 侧边栏常驻可见时，这些变更与 swipe 菜单收起、Alert 关闭或 `List(selection:)` 更新叠加，易导致 `UpdateCoalescingCollectionView` diff 条目数错位。
  3. 核查是否由极快连续操作（如新建后立即左滑改名）或 swipe 菜单收起叠加触发；若发现只能靠在测试里加 `sleep` 绕开，**先回来向作者说明，不要闷头补偿**。
- **排查与验收要求**：
  - 本机升级 Xcode 27.3 后仅保留 **iOS 27.3（24C64）** 运行时（已含 `iPad Pro 13-inch (M5)`、`iPad Pro 11-inch (M5)` 与 `iPhone 18 Pro Max`，默认未建 `iPhone 13 mini`，原 iOS 27.2 运行时已移除）；测试时通过临时 `-xcconfig` 指定独立 `PRODUCT_BUNDLE_IDENTIFIER`（如 `PRODUCT_BUNDLE_IDENTIFIER = $(TEST_ID_$(TARGET_NAME))`），避免覆盖模拟器上已安装的 App。
  - 修复后在 iPad 模拟器上对 `MDMdEUITests/MDMdERegressionTests/testRenameRightAfterCreateKeepsLatestText` 执行 **`-test-iterations 5`** 全部通过且无新增 `.ips` 崩溃报告，同时在 `iPhone 13 mini` 上也照常通过。
  - 根因确认后同步把系统/SwiftUI 坑位写入 `docs/pitfalls.md`「导航栏、列表、菜单与玻璃」一节。

---

### 阶段 2：预览、交互、边界与工程脚本收尾（P2 / P3）

#### 2A. 预览管线：标题锚点与 Mermaid 主题切换

- **位置**：`spikes/02-preview-web/src/preview.js:289-313`、`646-710`（及 `public/index.html`、`test/verify.mjs`、App 侧锚点跳转桥接脚本）。
- **改动**：
  1. **标题锚点去重与命名空间隔离**：
     - 改用 `usedIds = new Set()` 记录最终已分配 ID（预置页面内部保留 ID，如 `content`，或改用独立前缀配合 `scrollToAnchor` 跳转），避免 `# a`、`# a-1`、`# a` 生成两个 `a-1`，避免 `# content` 与 `<article id="content">` 撞名。
     - 核对 DOMPurify 对 `Links`、`Images`、`Name` 等英文标题 `id` 的剥离（由 `SANITIZE_DOM` 防 DOM Clobbering 触发），采用 `user-content-` 前缀或专用跳转属性方案（参考 GitHub `user-content-<slug>` 约定），确保 `#links`、`#images`、`#name` 与 `#content` 点击均可正确滚到对应标题，同时不引入 DOM Clobbering 风险。
     - 对齐 GitHub 常见 slugify 规则（「第一章 · 总论」「Q & A」、全角空格、带组合音标字符 `\p{M}`）。
  2. **Mermaid 主题切换防缓存污染**：
     - 将 `mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme })` 移入 `renderSingleMermaidBlock` 的串行渲染队列内部（每次 `mermaid.render` 前先检查 `gen === renderGeneration`，再按当前任务的 `theme` 初始化）；或确认每次切换主题时先递增 `renderGeneration` 再触发渲染。
  3. **重建与测试**：
     - 重新运行 `cd spikes/02-preview-web && node build.mjs`。
     - 在 `test/verify.mjs` 补入回归断言：`# a` / `# a-1` / `# a` / `# content` / `# Links` / `# Images` / `# Name` / `# 中文` / `# 中文` 全部 `id` 唯一、不与 `<article id="content">` 撞名、且通过跳转接口能命中对应 `<h1>`；补充 Mermaid 渲染途中切换主题不产生串色缓存键的验证。

#### 2B. 编辑器、界面与文件入口小修

- **外接键盘文件树方向键（Q1 已定）**：`App/Sources/UI/FileTreeView.swift:53-62`。改为**仅移动选中高亮，按回车打开**，避免按方向键连开新标签页或误弹图片/PDF 全屏预览（注意保持点击与 VoiceOver 打开正常）。
- **收起态顶栏小胶囊横屏点按区下沿溢出（残留，需重跑复核）**：
  - 现状：原 iPhone 13 mini 竖屏 `testScrollChromeRestoresAfterRotationAndForeground` 失败已在 `13e922d`（2026-12-13）修复（把 44pt 透明点按层与无障碍节点独立到 `.glassEffect` 与长按菜单外层；竖屏 `firstRowMidY = 22`、`collapsedHeight = 44`，点按区 `[0, 44]` 完全落在 `.safeAreaBar(edge: .top)` 内）。
  - 残留（代码推导，未在模拟器实测）：`App/Sources/UI/WorkspaceShell.swift:1261` 横屏（`verticalSizeClass == .compact`）有 `.padding(.top, 10)` 且 `WideTopBar` `barHeight = 40`，故 `firstRowMidY = 30`；`App/Sources/UI/ScrollChrome.swift:257-263` 算出 `collapsedTop = 15`、`collapsedHeight = max(44, 15 + 30 + 4) = 49`（超大字号 `pillHeight = 34` 时 `51`）；而 `App/Sources/UI/AddressBarView.swift:181-190` 的 44pt 点按区以 `y = 30` 对称居中，落在 `[8, 52]`——**下沿超出顶栏 3pt**（大字号超出 1pt，`dy = 0.95` 落在 `49.8pt > 49pt`）。外层挂在 `.safeAreaBar(edge: .top)`（`WorkspaceShell.swift:1103`），超出部分可能穿透到底下正文。
  - 改法原则：**优先不改变看得见的尺寸**（例如保持顶栏 49pt 与小胶囊居中 `y = 30` 不动，将透明 44pt 点按热区向上夹进顶栏范围 `[5, 49]`，横屏上方原本有 15pt 留白）；若必须调高 `collapsedHeight`（如 49 → 52pt）或移动胶囊等可见尺寸，**动前先向作者确认**。同时核查 `firstRowMidY == 0` 兜底分支并修正 `testScrollChromeRestoresAfterRotationAndForeground` 第 281 行「约 28pt」的过期注释。
  - 验证：在 `iPhone 13 mini` 模拟器上重跑 `testScrollChromeRestoresAfterRotationAndForeground`（`13e922d` 之后未经构建 36 复跑），并补充横屏收起后点小胶囊下沿的断言；注：升级 Xcode 27.3 后本机已自带 `iPhone 18 Pro Max`（iOS 27.3），但 `iPhone 13 mini` 需先按需新建或在真机复核。
- **收紧 `receiveIncomingFile` 接管范围**：`App/Sources/Model/WorkspaceStore.swift:489-500`。将条件从「沙盒内且不在 `Documents/` 或在 `Inbox`」收紧为明确仅接管 `Documents/Inbox` 与 `NSTemporaryDirectory()`（规范路径对比），不再把 `Library/Caches` 等无关目录文件挪进「外部文稿」。同步更新注释与测试（`testReceiveIncomingCacheFileIsNotMoved`：在 `URL.cachesDirectory` 建临时文件调用 `receiveIncomingFile`，断言原件仍在且按独立外部文件登记）。
- **代码块尾部伸长刷新旧末行底圆角**：`Packages/MarkdownCore/Sources/MarkdownCore/CodeBlockMap.swift:400-416`。补齐 `newEnd > oldEnd` 方向（当 `oldEnd` 在编辑点之前或处时回退 1 码元重绘旧末行，去掉残留的下圆角），并补单测。
- **切文稿首帧预览行号与外部改名**：`App/Sources/UI/DocumentTabView.swift:103`、`178-190`、`299`。消除 `previewInitialLine` 仅在 `.onChange(of: path)` 更新导致 `updateUIView` 首帧拿到「新 `path` + 上一篇行号」的问题（按 `session` 与 `model.windowID` 直接派生或绑定 path），并避免外部改名同一会话时误重置阅读位置。
- **`FormatBarModule.teardown()` 补发收起状态**：`App/Sources/Editor/Modules/FormatBarModule.swift:126-133`。若会话在键盘收起动画结束前释放，确保通知外部 `onScreen = false`（防止窄屏底部常驻面板不回归）。
- **`resolveConflict(using:)` 写块复核**：`App/Sources/Model/DocumentSession.swift:916-960`。在 `NSFileCoordinator` 写块内复核磁盘正本是否与备份时一致（若在备份读与覆盖写之间发生变化，中止覆盖并提示重试，或将备份读与覆盖写合并校验）。

#### 2C. 脚手架脚本与测试有效性修复

- **`scripts/third-party-notices.mjs:170-173`（Q2 已定）**：标准 MPL-2.0 正文本身就包含 Exhibit B 模板章节，当前正则 `/exhibit\s+b|incompatible\s+with\s+secondary\s+licenses/i` 会误杀所有附带标准 MPL-2.0 全文的包。修正为拦截真正宣告 Exhibit B 生效的标识/文本（如 SPDX `MPL-2.0-no-copyleft-exception`、声明中非模板的 `"This Source Code Form is “Incompatible With Secondary Licenses”"` 且排除位于 `Exhibit B - Incompatible With Secondary Licenses Notice` 附录模板内的情形，并考虑要求纯 MPL-2.0 依赖登记人工确认表）。**同时按 Q2 补充真正的 `--check` 命令行入口**，支持直接运行 `node scripts/third-party-notices.mjs --check` 独立校验已生成的第三方声明文件（保留现有 `build.mjs` 调用接口）。
- **`scripts/cla.test.mjs:253-258`**：移除第 12 个测试 mock 中的 `&& optional`（改为对 `git/ref/heads/cla-signatures` 恒在 `optional` 为真时返回 `null`、为假时抛 404 错误），验证它确实能拦住旧版 `f22f4d6:scripts/cla.mjs` 漏传 `optional` 的 bug。
- **`scripts/bootstrap.sh:17-21`**：将 `cmake` 拆为 `optional` 提示（仅实验 04 需要），不再置位 `MISSING=1` 阻断常规检查。
- **补强两处单测覆盖缺口**：
  - `RichTextHTMLRenderer.isSafeHref` 直接测试含 Tab / C0 / DEL 控制字符的输入（不先被 `InlineParser` 拦掉）。
  - `ClipboardModule` 补测真正决定行为的 `hasTextType` / `public.file-url` 门控路径。

---

### 阶段 3：状态层结构重构（先契约、后拆分，不改外部行为）

> **前置条件**：阶段 1 与阶段 2 全部通过；本阶段原则上不引入功能变更。

#### 3A. 拆分 `App/Sources/Model/DocumentSession.swift`（1,831 行）

- `DocumentSession.swift`：核心状态、生命周期、读写与 `DiskReloadResult`、单步保存协调（或把串行保存队列独立为 `DocumentSaveCoordinator.swift`）。
- `DocumentSessionPool.swift`：从 `L1440` 迁出 `DocumentSessionPool`（会话池、多窗口引用计数、空闲修剪、并发全量落盘）。
- `DocumentSession+Conflict.swift`（或 `DocumentConflictResolver.swift`）：三个冲突解决入口与全版本备份逻辑（`L829-1019` 附近）。
- 尽量将不依赖 `UIKit` 的纯判定逻辑（如 `DiskReloadResult` 判别、冲突备份文件名截断）下沉至 `Packages/MarkdownCore` 并配单元测试。

#### 3B. 拆分 `App/Sources/Model/AppModel.swift`（4,126 行）

- `AppModelTypes.swift`：纯值类型与请求模型（`DocDisplay`、`NavButtonBehavior`、`FileTreeOpenBehavior`、`QuickOpenMode`、`BrowserTab`、`Pending*`、`ActiveSheet`、`AppVersion` 等，`L19-382`）。
- `SharedAppStore.swift`：跨窗口共享状态（`L383-1301`），可按需将 iCloud / 偏好同步桥接拆为独立协调方法或文件。
- `WindowModel.swift`：单窗口核心状态与标签页列表。
- 按高内聚职责抽离（每块控制在 ~400–700 行，避免再出现 4,000 行大文件）：
  - `WindowModel+Navigation.swift`（或独立 `TabNavigationCoordinator`）：统一承载带 `(sourceTabID, expectedDocument)` 事务绑定的 `leaveCurrentDocumentIfNeeded`、`closeAfterSavingStandaloneTabs`、前进/后退/历史跳转与 `openFile`。
  - `WindowModel+Search.swift`：路径直达、异步防抖全文搜索与全局替换。
  - `WindowModel+FileOperations.swift`：协调文件操作与多窗口广播（`L2863-3603`）。
  - `WindowModel+Persistence.swift`：跨窗口引用更新与持久化。

#### 3C. 拆分 `App/Sources/Model/WorkspaceStore.swift`（3,657 行，Q3 已定：3B 后立即拆）

按其现有 `// MARK:` 边界拆分：

- `WorkspaceStore.swift`：核心存储字段、默认工作区初始化、查询辅助与附件位置设置。
- `WorkspaceStore+ExternalFiles.swift`：独立外部单文件接入与安全书签挂载（`L458-1305`）。
- `WorkspaceStore+ICloud.swift`：iCloud 容器状态、首次初始化、回收与实时同步状态（`L1306-2015`）。
- `WorkspaceStore+Scanning.swift`：目录树扫描与索引构建（`L2016-2317`）。
- `WorkspaceStore+FileOperations.swift`：协调写盘与文件操作（`L2437-3420`）。
- `WorkspaceStore+Coordinator.swift`：`NSFileCoordinator` 底层后台封装（`L3421-3657`）。

---

### 阶段 4：将预览前端迁出实验目录至 `Web/Preview/`

> 遵循 `docs/decisions.md:820` 既有约定；**必须在接入阶段 1 链接语言服务（`spikes/03-language-service`）之前完成**，后续语言服务照搬同一模式迁入 `Web/LanguageService/`。

1. **目录迁移**：
   - 将 `spikes/02-preview-web/` 的生产源码（`src/`、`public/`、`package.json`、`package-lock.json`、`build.mjs`、`test/`）迁入 `Web/Preview/`。
   - `spikes/02-preview-web/` 按冻结约定保留 `README.md` 注明已迁入正式目录 `Web/Preview/`，移除重复维护的生产构建产物（或按作者习惯精简，确保正式工程不再有任何指向 `spikes/` 的引用）。
2. **改造构建与白名单输出**：
   - `Web/Preview/build.mjs` 第 15 行改用 `fileURLToPath(new URL('.', import.meta.url))`（兼容含空格路径）。
   - `Web/Preview/dist/` 改为**纯生产白名单输出**（`index.html`、`preview.js`、`preview.css`、`third-party-notices.json`、`vendor/`）；不再把 `demo.html`、`samples/`、`THIRD-PARTY-NOTICES.md` 混入 `dist/`（人类可读的 `THIRD-PARTY-NOTICES.md` 输出至 `Web/Preview/THIRD-PARTY-NOTICES.md`；测试/演示静态资源由 `test/verify.mjs` 直接映射仓库顶层 `samples/` 与 `public/demo.html`）。
   - **GPLv3 第 6(d) 条约束（`docs/decisions.md:812`）**：继续将 `Web/Preview/dist/`、锁文件、源码与构建脚本提交入库，确保打标签后可完整复现。
   - 新增产物一致性检查模式（如 `node build.mjs --check` 或 `scripts/check-web-dist.mjs`），在临时目录重建并与 `Web/Preview/dist/` 逐字节对比防漂移。
3. **清理 `project.yml`**：
   - 资源路径由 `spikes/02-preview-web/dist` 改为 `Web/Preview/dist`（确认 App 侧运行时读取的相对路径 `dist/...` 不变）。
   - 移除 `postBuildScripts` 中针对 `dist/samples`、`dist/demo.html`、`dist/THIRD-PARTY-NOTICES.md` 的黑名单 `rm -rf`（仅保留 Release 剔除顶层 `samples/`）。
   - 重跑 `xcodegen generate` 并分别验证 Debug 与 Release 构建产物目录。
4. **同步全仓库引用**：
   - `Packages/MarkdownCore/Tests/MarkdownCoreTests/LegalNoticesTests.swift`（JSON 路径与 `notices.generator` 断言）
   - `scripts/bootstrap.sh`、`scripts/gen-emphasis-fixtures.mjs`、`scripts/gen-inline-fixtures.mjs`
   - `AGENTS.md`、`README.md`、`docs/decisions.md`、`docs/pitfalls.md`

---

### 阶段 5：阶段 1 上架前剩余事项与低优观察项（不阻塞阶段 1–4）

#### 上架前主线事项（承接自旧审计与 `docs/roadmap.md`）

- **英文本地化（P1-16）**：接入 `.xcstrings` 与 `String(localized:)`，覆盖 SwiftUI 界面及模型层提示/默认文件名（按作者拍板当前暂留 `CFBundleLocalizations` 中的 `en` 声明以维持英文系统 `iCloud Drive > MDMdE` 名称）。
- **链接语言服务接入**：将 `spikes/03-language-service` 迁入 `Web/LanguageService/` 并经 `JSContext` 接入 `App/`（断链检查、反向链接、路径/锚点补全、改名同步引用）。
- **iPhone Duo 布局适配**：2027 年 4 月起提交审核必须附 Duo 截图（见 `docs/safari-tabs.md` 与 `docs/roadmap.md`）。
- **合规与发行**：隐私政策网址、中国大陆 ICP 备案（需付费开发者账号与发布证书）、欧盟 DSA 经营者身份申报、正式上架及合并首份外部 PR 前的开源许可律师审阅（见 `docs/decisions.md` ADR-009）。

#### 已知观察项 / 有意取舍（记录在案，按需处理）

- **P1-8 预览媒体 4 MiB 窗口**：仅对 `bytes=N-` 开放式请求生效，播放器若发送显式整段区间会绕过。
- **P1-13 弹窗单一互斥槽**：异步错误弹窗会暂时关闭正在显示的 QuickLook 或文件选择器并在之后重开（丢失浏览位置）。
- **P1-14 下载活跃期续期**：封顶 300 秒；若断网时系统持续报「正在下载」，打开文稿需等 5 分钟才超时（以前 30 秒），需飞行模式实测决定是否调低。
- **P1-15 空云端首台设备**：全新 Apple ID 第一台设备且云端本来为空时，iOS 是否保证触发 `InitialSyncChange`（若不触发，待补种的本机非默认偏好与收藏需待下次通知或改动才上云），需真机核实。
- **P1-4 多类型剪贴板**：当前「凡带 `public.file-url` 就不当文字」，若某来源同时登记纯文字与文件 URL 会按附件插入。
- **OLED 切换整篇重套**：避免长文代码块接缝的取舍，可能带回长文滚动跳动，暂不算缺陷。
- **YAML 特殊标签**：显式 `!!set`、`!!omap` 渲染为空表，`!!binary` 按字节展开（旧小问题）。
- **UI 测试时序脆弱性**：iPhone 13 mini 上 `testCollapsedFileSheetShowsFiveButtons`（标题边距断言）与 `testRenameRightAfterCreateKeepsLatestText`（创建弹窗 Alert 未出现）在首轮连跑时偶发失败、随后在构建 35/36 单独复测 4 次全通过，未判定为回归（注意：与 iPad 上 `testRenameRightAfterCreateKeepsLatestText` 的 `UICollectionView` 崩溃不同，后者已在 **阶段 1E** 独立跟踪）。

---

## 五、统一自动化验收命令

按改动范围运行对应命令（全部须通过且 Swift 6 零警告）。注：2026-12-15 升级 Xcode 27.3 后，部署目标仍为 `27.2`，日常模拟统一在 `OS=27.3`（24C64）上运行；默认未建 `iPhone 13 mini`，执行前需按需新建或换用已装机型：

```bash
# 1. 纯逻辑包（无 UIKit 依赖）
cd Packages/MarkdownCore && swift test

# 2. CLA 脚本测试与第三方声明校验（--check 入口在阶段 2C 补齐后启用）
node --test scripts/cla.test.mjs
node scripts/third-party-notices.mjs --check

# 3. 预览管线（阶段 4 迁移后将路径改为 Web/Preview）
cd spikes/02-preview-web && node build.mjs && node test/verify.mjs

# 4. 链接语言服务（改动或迁移时）
cd spikes/03-language-service && node build.mjs && node test/bare-vm.test.mjs 1000

# 5. 生成正式工程并运行模拟器模型单测（按本机已安装模拟器调整名称）
xcodegen generate
xcodebuild -scheme MDMdE -destination 'platform=iOS Simulator,name=iPhone 13 mini,OS=27.3' \
  -only-testing:MDMdEModelTests test

# 6. 模拟器构建（含 UI 测试目标）与 Release samples 剥离抽查
xcodebuild -scheme MDMdE -destination 'generic/platform=iOS Simulator' build-for-testing
xcodebuild -scheme MDMdE -configuration Release -destination 'generic/platform=iOS Simulator' build

# 7. 专项 UI 回归（使用临时 -xcconfig 独立包标识，避免覆盖已装 App）
# 阶段 1E：iPad 边栏改名稳定性（5 轮）+ iPhone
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
```

---

## 六、需要人在真机上验收的清单（合并去重，未验证）

涉及输入法、手势、动画、系统弹窗、双设备 iCloud、File Provider 权限与视觉表现，均**尚未在真机验收**：

### 数据安全与双真机 iCloud

- [ ] **仅改时间戳不丢字**：另一台设备或电脑端保存相同内容（或只更新时间戳）后，在本机继续打字，停笔超过 2 秒后确认文字仍在、编辑器文末空行未被抹掉；顺便确认 `resourceValues` 与 `attributesOfItem` 修改时间精度一致。
- [ ] **移出/删除后的离开保护**：从「文件」App 打开外部文稿或工作区文稿，编辑后在外部移出工作区或删入废纸篓；尝试普通返回、同标签切换文稿、关闭标签页，确认弹出另存副本/放弃/取消提示且不写回旧路径；双窗口共享时逐次关闭，确认仅在最后一个窗口离开时触发；删除横幅点显式关闭仍可直接放弃。
- [ ] **单文件书签与重启恢复**：从「文件」App 单独打开未挂载文稿，输入后 1 秒内关闭最后一个标签页，检查「最近关闭」、重启恢复与书签失效后的重新授权提示。
- [ ] **双真机真实 `NSFileVersion` 冲突**：冷启动不抢建「斟酌笔记 2」；制造真实冲突后依次测「保留我的版本」「重新载入磁盘版本」「选择历史版本」，确认不重锁死循环、不漏备并发版本；测试 75+ 汉字长文件名冲突备份落盘；无本机改动但有冲突时，关闭「使用iCloud云盘」应被中止。
- [ ] **首次同步与换号隔离**：全新 Apple ID 第一台设备开启「同步设置与个人收藏」，确认偏好与收藏是否上云；空缓存首次同步期间修改收藏与偏好，再切换 Apple ID，确认旧账号路径不出现在新账号中。
- [ ] **大文件下载与飞行模式**：大于 50 MB 云端音视频/长文按需下载超过 30 秒不提前超时；飞行模式下打开云端未下载文稿，确认超时等待时长是否可接受。

### 剪贴板、文件与外部集成

- [ ] 从「文件」App 拷贝或拖入 `.json`、`.csv`、`.md`、`.swift` 等文本文件，确认按附件保存而非插入 `file://` 路径；拷贝/拖入 JPEG、HEIC、GIF 与含 HDR GainMap 照片，确认同秒连插不互相覆盖、原格式/动图/方向保留。
- [ ] 从「文件」App 打开 `Documents/` 下隐藏文件（如 `.gitignore`），确认原地登记不挪入「外部文稿」；独立外部单文件不显示「重新命名」，移除文案明确无损。
- [ ] 挂载数千文件的文件夹，连续创建/改名并触发/取消全局替换统计，检查主线程流畅度。

### 编辑器、输入法与预览

- [ ] 文末无尾换行时点格式栏或按 `⌘B`/`⌘I`，标记插在文末不甩回行首；已闭合 YAML 头/代码块后回车的新空行可用格式栏；未闭合围栏内边写边换行，旧末行下圆角及时刷新；文末按两次回车切去别的 App 再回来，确认选区、撤销与空行保留。
- [ ] 开行号检查文末空行行号、行首/行尾行内代码胶囊圆角不被裁；切换 OLED 纯黑模式滚到长文底部检查代码块接缝；中文拼音组字期间点地址栏 `×` 立即清空；实验 01 遗留真机项（第 7、13、14、16 题）与编辑菜单链接打开。
- [ ] 预览点击中文、重名（`# a` / `# a-1` / `# a`）及特殊英文标题（`# content`、`# Links`、`# Images`、`# Name`）`#锚点` 与脚注链接，确认滚动精准且底部脚注不破坏并排滚动同步；浅色下打开 5 张以上 Mermaid 图的文稿，渲染途中切深色再切回浅色，确认无串色缓存且屏外图表正常重绘。
- [ ] 长按工作区链接点「拷贝链接」确认无 `mdmde-asset://` 前缀；播放本地较大视频（含拖动进度条不阻塞同页图片）与预览音频。

### 界面、导航、键盘与打包

- [ ] iPhone 竖屏编辑期间边缘右滑返回、点链接、切页或 `⌘W` 关页（含键盘收起动画中途释放会话），确认底部常驻文件面板与 5 键控制栏正常回归；在标签页总览关闭未保存/锁定文稿，确认淡出后补救框正常弹出且不锁死设置/共享。
- [ ] 无障碍超大字号（AX3–AX5）下下滑收起顶栏，确认高度严格变小；手机竖屏与横屏收起顶栏后，点小胶囊下方留白（靠近顶栏底边）均可展开顶栏且不穿透给正文；浅色/深色切换检查已选标签胶囊边框与底色。
- [ ] iPad 边栏展开状态下新建文稿后立即左滑「重新命名」，连续多次操作确认列表更新流畅、不闪退。
- [ ] iPad 宽屏与手机横屏标签栏：单起始页不显示 `×`、点左侧 `×` 不误触前标签、展开/收起边栏时当前标签自动居中；外接键盘在文件树中按方向键仅移动高亮、按回车打开。
- [ ] iPad 双窗口同开一篇文稿，关闭窗口 1 后验证窗口 2 链接点击、Toast、保存失败提示与标签页重启恢复正常。
- [ ] 归档正式 `.ipa`，解包确认不含 `samples/`、`demo.html`、`THIRD-PARTY-NOTICES.md`（阶段 4 后另确认 `dist/` 仅含白名单文件）。
