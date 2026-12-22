# ADR-007 工作区与文件

这一组文档只写现在有效的规则。改规则就改原文，被取代的当场删掉，不追加带日期的「补」；为什么改、改了哪些代码、怎么验证的，写在提交说明里。
2026-12-19以前按日期追加的完整记录（41条「补」）在`git show 0dbf216:docs/decisions.md`里，只供查证，不作依据。
界面上的整句文字以代码为准，这里只写规则和必要的关键词，不抄整句。

## 分篇

| 文件 | 管什么 |
| --- | --- |
| [open-and-workspaces.md](open-and-workspaces.md) | 工作区的种类与分区、打开与导入、外部文件夹（书签、挂载、取名）、文件类型、路径的显示与输入 |
| [sessions-and-saving.md](sessions-and-saving.md) | 文稿会话、编码、保存、外部修改与冲突、和原件断开、补救框、外部移动与文件变化通道、iCloud整块冻结与恢复、多窗口、等回答的请求 |
| [file-operations.md](file-operations.md) | 删除、移动、拷贝、同名替换、被文稿挡下、文件名规则、附件与图片粘贴、剪贴板 |
| [icloud-and-sync.md](icloud-and-sync.md) | 专属iCloud容器、开关、「斟酌笔记」、与Git互斥、设置与收藏同步、收藏的显示 |
| [index-and-mounts.md](index-and-mounts.md) | 文件索引怎么分份扫描、什么时候换上，启动时外部文件夹先怎么列，外部文件夹的挂载表 |
| [code-conventions.md](code-conventions.md) | `WorkspaceStore`、文件协调、同步状态表、会话按窗口的状态、预览前端的资源布局等 |

## 重构期间（2026-12-18起）

借鉴VS Code的重构正在进行，已实施R1（设置与收藏同步改三方合并）、R1b（同步前提）、R2（[会话与会话池](code-conventions.md#会话和会话池)）、R3（[本地备份与恢复](sessions-and-saving.md#本地备份与恢复)）、R4（[会话去留](sessions-and-saving.md#会话去留)）、S4（[预览前端](code-conventions.md#预览前端)）、R5（含G1，[保存](sessions-and-saving.md#保存)）、R6（[外部移动与文件变化通道](sessions-and-saving.md#外部移动与文件变化通道)、[路径身份](file-operations.md#文件名)）、R11（[iCloud整块冻结与恢复](sessions-and-saving.md#iCloud整块冻结与恢复)）、G2（[文件协调](code-conventions.md#文件协调)）和G3（[外部文件夹的挂载表](index-and-mounts.md#外部文件夹的挂载表)）。
**待实施的决定只以交接目录`~/Downloads/MDMdE-重构交接/决定.md`为准**，这里不复述；这里写的是代码现在的样子。`决定.md`只放还没实施的，做完一项就把规则写进这里、从`决定.md`删掉，同一条不在两处。
某条现状会被重构取代的，在原处标「将被Rx取代」，改那一处之前先读`决定.md`的对应条目。做完一项，把这里的现状改成新规则、去掉标记。

已经标出的：

| 重构项 | 取代这里的哪些现状 |
| --- | --- |
| R8 弹窗排队 | 后台错误用提示框（如保存失败弹警告） |

## 界面用词

- 说「保存」，不换成「存储」。说「更改」不说「改动」：「未保存的更改」「保存更改」「放弃更改」。代码注释、日志、文档里叙述性的「改动」不改。
- 口吻照系统App：句子短，用「无法」「尚未」「已被移动或删除」「不可用」，不说「存不进」「用不了」「打不开」；要用户点按钮时说「轻点“…”」。
- 斟酌另存的副本文件名也照这条：「原名 (未保存的更改 时间)」（`MarkdownCore.BackupFileName.unsavedCopy`）。以前存下的「未保存的改动」不改名。

## 未定

- 提供器不回应时，新建、改名、移动、复制、粘贴、导入、删除在窗口上没有进度，也没有取消的入口。代码能取消（见[code-conventions.md](code-conventions.md#文件协调)），样子等作者定。
- `ICloudSyncService`里`onInitialGatheringFinished`、`hasFinishedInitialGathering`、`monitorsMetadataQuery`已经没人用，删不删（模型测试里元数据查询不启动，删了测不到）。
- 地址栏只写「我的iPhone/a.md」时，「我的iPhone」被当成分区前缀，会落到分区里排在前面的同名文稿，不一定是叫「我的iPhone」的那个根文件夹（见[open-and-workspaces.md](open-and-workspaces.md)）。
- 别的App的文件夹挂上后显示「Documents」、挂整个「我的iPhone」看不到各App的文件夹：系统限制，作者定照现状；以后要改先问作者（见[open-and-workspaces.md](open-and-workspaces.md)）。

## 已知问题

「我的iPad」上的书签过一段时间后访问失败是系统缺陷（论坛807611，FB21290658），要有重新选择文件夹的引导（外部文件夹那一行给「重新选择…」）。

真机验收的步骤和清单在交接目录`验收.md`。
