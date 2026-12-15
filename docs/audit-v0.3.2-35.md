# 斟酌 v0.3.2-35 审计与修复记录

2026-12-15。审查对象：标签 `v0.3.2-35`（版本 `0.3.2`，构建 `35`，提交 `f22f4d6`）。覆盖本次标签增量（`v0.3.2-34..v0.3.2-35`，纯 SwiftUI 标签栏与系统文件树单行选中）及自 `v0.1.9` 以来新增的核心子系统（iCloud 云盘同步、冲突全版本备份、扁平化根目录散文稿、三分区文件树、图片粘贴转码、多窗口会话池）。

严重度口径沿用 `docs/audit-v0.1.9.md`：P0 崩溃、丢数据、破坏用户文件；P1 核心功能失效、安全边界绕过、严重并发/状态卡死；P2 体验缺陷、性能隐患（主线程阻塞）、规则或配置偏差；P3 编译警告、细节与文档漂移。

---

## 2026-12-15 修复进展

本轮已修复全部可落地的 P0 / P1 / P2 / P3 问题（共 40+ 项），仅 **P1-16（英文本地化）** 按作者拍板暂留 `CFBundleLocalizations` 内的 `en` 声明（维持英文系统下 `iCloud Drive > MDMdE` 名称），全量 `.xcstrings` 英文本地化留待后续专项完成。

### 核心修复汇总

- **P0（6/6 全部修复）**：
  - **P0-1**：`DocumentSession` 新增 `isResolvingConflict` 并在 `onStateChanged` 与 `canEdit` 中纳入守卫，防止真实 `NSFileVersion` 冲突选「保留我的版本」时写盘中途重锁写盘闸门；`resolveConflictByKeepingLocal` 与 `resolveConflict(using:)` 补齐磁盘文件存在时读盘失败阻断覆盖。
  - **P0-2**：`DocumentSession.flushSaveIfNeeded()` 在等待前序 `savingTask` 返回后自动补存期间新输入的文本；`DocumentSessionPool.flushAllSaves()` 改为并发保存，避免单篇慢速云盘文稿耗尽后台保存时间窗。
  - **P0-3**：关闭标签页与同标签切换离开文稿前，若全应用无其他窗口/标签引用该文稿且存在未落盘改动或冲突，无论是否独立外部文稿均先尝试落盘并在失败时走补救弹窗；多窗口下 `resolveUnsavedClose` 仅在无他窗打开该文稿时才放弃共享会话。
  - **P0-4**：`DocumentSession` 新增 `markDeletedRemotely()` 同步置位 `wasDeletedRemotely`、写盘闸门并停自动保存，供外部移出工作区时调用，保留「已在别处被删除」横幅与「另存副本」；同时识别 `.Trashes` 废纸篓路径并支持独立外部文稿外部改名无损迁移。
  - **P0-5**：`WorkspaceStore.receiveIncomingFile` 仅接管 `Documents/Inbox` 与 `tmp/` 内的系统转交拷贝，落在 `Documents/` 内但未被索引的文件（如 `.gitignore`、`.git/config`）原地登记，绝不挪进 `Documents/外部文稿/`。
  - **P0-6**：`WorkspaceStore.mountExternalFolder` 去除末尾 `workspaces.last!` 强解包，改为抛出 `CocoaError(.fileNoSuchFile)`。
- **P1（15/16 已修复，P1-16 留作后续英文本地化专项）**：
  - **P1-1 / P1-2**：`FormatBarModule.currentParagraph()` 改用 `min/max` 裁剪避免文末无尾换行时 `NSIntersectionRange` 把光标甩回行首；`CodeBlockMap` 新增 `isUnclosedAtEnd`，允许已闭合块后的文末空行使用格式栏并继续禁用未闭合围栏/公式块内格式化。
  - **P1-3**：`CodeBlockMap.restyleRange` 支持 YAML 头闭合/破坏从位置 0 起重套样式以及缩进块缩短回退重绘底圆角；`ParagraphIndex` 维护前序脏区间并在删除 Setext 下划线或拆分多行强调后重套前驱段落。
  - **P1-4**：`ClipboardModule` 与 `EditorTextView` 将来自「文件」App 的文本类文件引用（`.json`/`.csv`/`.yaml`/`.md`/`.html`/`.swift` 等）按附件处理，不再退回插入 `file://` 路径。
  - **P1-5 / P1-6**：`RichTextHTMLRenderer.isSafeHref` 改用严格协议白名单并拒绝所有控制字符，`InlineParser` 拒绝 `<...>` 链接内的 C0/DEL 控制字符；`WorkspacePath.resolveLink` 在百分号解码后拦截跨作用域 `:`/`iCloud:`/`Device:`，`LocalLinkMatch` 仅对第 0 段剥离作用域前缀并核对作用域一致。
  - **P1-7 / P1-8 / P1-9 / P1-10**：预览 `yamlValueToHtml` 增加 `WeakSet` 环检测、深度上限 12、`Date` 优先判断与 `try/catch` 回退；iCloud 媒体下载后按解析后的真实路径复核 `!isDir` 与 `allowedExtensions`，`WorkspaceAssetSchemeHandler.ioQueue` 改为并发队列并对开放式 Range 响应按 4 MiB 窗口分段返回 206；Mermaid 暗色切换补传 `renderGeneration`、补齐 `gen !== undefined` 守卫并串行化 `mermaid.render()`；`GFMPreviewWebView` 切文稿时复位崩溃计数/同步行、用户拖动清除 `lastSyncedLine`、回调按 `activeDocumentPath` 防串稿。
  - **P1-11 / P1-12 / P1-13**：修复根目录散文稿地址栏文件名空白与大小写不匹配弹窗空路径；`WorkspaceShell` 改用 `ObjectIdentifier` 追踪焦点编辑器与格式条，修复切页/关页后底部常驻面板消失；`WindowModals` 收敛为单一互斥呈现槽并受总览/共享态门控，`pinnedSheetVisibility` 按 `isPersistentSheetMounted` 钉住。
  - **P1-14 / P1-15**：`ICloudSyncService` 锁存 `pendingInitialGatheringFinished` 跨越防抖取消与后台暂停、`stopMetadataQueryImmediately` 取消 `resolveTask`、`ensureDownloaded` 在下载活跃期续期超时；`CloudPreferencesSync` 在本地空缓存未收到 `InitialSyncChange` 前暂缓补种/推送；`disableICloudDrive` 先停探测再计算待关路径；`WorkspaceStore.ensureDownloaded` 加任务身份守卫；`DocumentSession` 重载磁盘补齐 `revert(toContentsOf:)`、保留写盘队列时间戳、长文件名冲突备份按 UTF-8 255 字节截断、多窗口回调/滚动/截图按 `windowID` 隔离；按作者决定禁止在 App 内对原地打开的独立外部单文件重命名（模型拒写且界面隐藏入口）；根目录散文稿全面拦截 `Inbox`/`外部文稿` 保留名；重授权同目录去重且卸载/挂载外部工作区后同步迁移漂移的逻辑名；`WindowSceneReader` 忽略 `nil` 避免场景断开注销失灵，主窗口关闭后顺延持久化权限。
- **P2 / P3（全部修复）**：
  - `TabStripView` 补齐 `isClosable`（单起始页不可关闭）、收紧 `×` 命中区至 `[0, 32]` 杜绝越界、修正 VoiceOver 语义、监听宽度变化居中当前标签、首次挂载去动画并修复右缘对齐；
  - `FileTreeView` 恢复外接键盘 `List(selection:)` 导航并给根行/文件夹/空分区加 `.selectionDisabled(true)`，独立外部单文件改用「移除 / 从列表中移除」无损文案，修复虚拟「外部文稿」多余菜单与根目录散文稿粘贴；
  - `WorkspaceShell` 边缘侧滑起手一次性缓存摘要消除逐帧读盘，收窄 `detailLeadingPan` 拦截范围，取消/失败手势不再提交导航；
  - `MovePickerSheet` 将 Git 仓库检测移入异步 `.task` 消除主线程 O(F×N) 扫盘并统一「我的iPhone/我的iPad」节标题；`SettingsSheet` 的可见性监听移到 `NavigationStack`；
  - `AddressBarView` 清除按钮支持取消中文组字并补齐挂窗补焦、全文搜索命中跳转目标行号、大字号上限保护与 `ScrollChrome` 小胶囊高度封顶；
  - 预览 `preview.js` 与桥接脚本生成 GitHub 风格标题锚点 ID、`[name]` 回退、跳过脚注行号保持滚动单调、修补 `mathjax.mjs` DOM Clobbering 与 `countRemoteMedia` HTTPS/SVG/picture 检测、长按拷贝去内部 scheme、横屏保留右侧滚动条边距、开启远程媒体保留阅读行、移除 `fatalError`；
  - 编辑器补齐 `CodeBackgroundLayoutFragment` 行内代码渲染面外扩、`FindModule` 避让顶部玻璃栏、`LineNumberModule` 文末空行行号、`WritingToolsModule` 保护链接左标记、`StylingModule` OLED 全文重套、`ListContinuationModule` 走回调范围、`EditorContainerController` 交还容器保留焦点、移除载入重复解析；
  - Release 构建经 `project.yml` 后置脚本与 `#if DEBUG` 双重剔除 `samples/`；修复 `third-party-notices.mjs`（`fileURLToPath` + MPL Exhibit B 拦截）、`cla.mjs`/`cla.yml`（空存档分支与尾空白）、`bootstrap.sh`（`-e`）、`testflight.mjs`（`--limit`、空日期排序与 `\r`）；`README.md` 同步版本、测试数与阶段 1 语言服务口径；清除全部 Swift 6 编译警告。

---

## 自动化验证结果

| 检查项 | 结果 |
| --- | --- |
| `Packages/MarkdownCore`（`swift test`） | **通过（207/207）**，0 警告 |
| 模拟器单测 `MDMdEModelTests` | **通过（82/82）**，0 Swift 警告 |
| 模拟器 `build-for-testing`（含 `MDMdEUITests`） | **通过**，0 Swift 警告 |
| Release 构建 `samples/` 剥离检查 | **通过**（Debug 保留、Release 已移除） |
| `spikes/02-preview-web`（`build.mjs` + Playwright WebKit `verify.mjs`） | **通过**（含循环 YAML、标题锚点与 `<picture>` 回归） |
| `spikes/03-language-service`（V8 JIT/`--jitless` + JSC JIT/`--useJIT=false`） | **通过** |
| `scripts/cla.test.mjs` & `third-party-notices.mjs --check` | **通过（12/12）**，82 组件全在白名单内 |
| 规范检查（UTF-8/无 BOM/LF、SPDX 头、盘古之白、编辑器四铁律、隐私清单） | **通过** |

---

## 需要人在真机上验收的清单

以下涉及输入法、手势、动画、系统弹窗、双设备 iCloud 与视觉表现，须在真机验收：

1. **双真机 iCloud 同步与真实冲突**：
   - 两台真机登录同一 Apple ID 开启「使用iCloud云盘」与「同步设置与个人收藏」：验证冷启动不会抢建「斟酌笔记 2」、新设备首次开启偏好同步不会覆盖旧设备云端设置；
   - 制造真实 `NSFileVersion` 冲突后点「保留我的版本」与「重新载入磁盘版本」，确认不会重锁死循环或重复生成冲突副本；测试 75+ 汉字长文件名文稿冲突备份正常落盘；
   - 大于 50 MB 的云端音视频/长文按需下载超过 30 秒，确认不会提前超时；从另一台设备把已打开文稿移出容器或删入废纸篓，确认弹出「已在别处被删除」横幅且可「另存副本」。
2. **文件与剪贴板交互**：
   - 从「文件」App 拷贝或拖入 `.json`、`.csv`、`.md`、`.swift` 文件到正文，确认保存为附件链接而非 `file://` 本地路径；
   - 从「文件」App 打开 `Documents/` 下隐藏文件（如 `.gitignore`），确认原文件不被挪入「外部文稿」；确认独立打开的外部单文件在文件树不显示「重新命名」，移除时文案明确为「从列表中移除（不会删除原文件）」。
3. **编辑器、输入法与预览**：
   - 文末无尾换行时点格式栏加粗/标题或按 `⌘B`/`⌘I`，确认标记插在文末不跳回行首；在已闭合 YAML 头/代码块后回车的新空行使用格式栏；打开行号检查文末空行显示行号、行首/行尾行内代码胶囊圆角不被裁；切换 OLED 纯黑模式滚到长文底部检查代码块接缝；
   - 预览中点击中文/重名标题 `#锚点` 目录链接与脚注链接，确认滚动平滑且底部脚注不破坏并排滚动同步；切换浅色/深色外观后滚动检查屏外 Mermaid 图表正常重绘；长按工作区链接点「拷贝链接」确认无 `mdmde-asset://` 前缀；播放本地较大视频确认可流畅拖动进度条且不阻塞同页图片加载。
4. **iPhone 竖屏、横屏与 iPad 多窗口 UI**：
   - iPhone 竖屏编辑正文期间边缘右滑返回、点文档内链接或 `⌘W` 关页，确认底部常驻文件面板与 5 键控制栏正常回归；在标签页总览关闭未保存/锁定文稿标签页，确认淡出后正常弹出补救提示框且不锁死设置/共享；
   - 中文拼音组字期间点地址栏 `×` 按钮，确认立即清空拼音；无障碍超大字号（AX3–AX5）下下滑收起顶栏，确认高度严格变小；
   - iPad 宽屏与手机横屏标签栏：单起始页不显示 `×`；点当前标签左侧 `×` 不会误触前一个标签；展开/收起边栏时当前标签自动滚回视野；外接键盘在文件树中用上下方向键切换文稿；
   - iPad 开两个窗口同开一篇文稿，关闭窗口 1 后验证窗口 2 的链接点击/Toast/保存失败提示与标签页重启恢复均正常。

---

## 阶段 1 上架前剩余事项

- **英文本地化（P1-16）**：按作者拍板保留 `en` 声明，待专项接入 `.xcstrings` 完成全界面与错误提示英文翻译；
- **链接语言服务接入（阶段 1）**：将实验 03 经 `JSContext` 接入 `App/`（断链、反向链接、路径/锚点补全、改名同步引用）；
- **iPhone Duo 布局适配**与**法务/隐私政策/ICP 备案/欧盟 DSA** 收尾（详见 `docs/roadmap.md` 与 `docs/decisions.md`）。
