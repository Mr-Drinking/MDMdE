# ADR-007 工作区与文件

这一组文档只写现在有效的规则。改规则就改原文，被取代的当场删掉，不追加带日期的「补」；为什么改、改了哪些代码、怎么验证的，写在提交说明里。
2026-12-19以前按日期追加的完整记录（41条「补」）在`git show 0dbf216:docs/decisions.md`里，只供查证，不作依据。
界面上的整句文字以代码为准，这里只写规则和必要的关键词，不抄整句。

## 分篇

| 文件 | 管什么 |
| --- | --- |
| [open-and-workspaces.md](open-and-workspaces.md) | 工作区的种类与分区、打开与导入、外部文件夹（书签、挂载、取名）、文件类型、路径的显示与输入 |
| [sessions-and-saving.md](sessions-and-saving.md) | 文稿会话、保存、外部修改与冲突、和原件断开、补救框、外部移动与文件变化通道、iCloud整块冻结与恢复、多窗口 |
| [encoding.md](encoding.md) | 不是UTF-8的原件怎么认、怎么选编码、怎么转成UTF-8 |
| [dialogs-and-notices.md](dialogs-and-notices.md) | 提示框、文件选择器、快速查看怎么排队、目标变了怎么办，后台出的错用横幅 |
| [file-operations.md](file-operations.md) | 删除、移动、拷贝、同名替换、被文稿挡下、文件名规则、附件与图片粘贴、剪贴板 |
| [unify-format.md](unify-format.md) | 「统一格式」：把已有的列表改成设置里的写法，改以前怎么留原件、怎么恢复 |
| [icloud-and-sync.md](icloud-and-sync.md) | 专属iCloud容器、开关、「斟酌笔记」、与Git互斥、设置与收藏同步、收藏的显示 |
| [index-and-mounts.md](index-and-mounts.md) | 文件索引怎么分份扫描、什么时候换上，启动时各份数据怎么等、什么时候才能清理记录，外部文件夹的挂载表 |
| [data-safety.md](data-safety.md) | 读写用户数据的六条总则，失败情况表、故障注入和随机序列怎么写 |
| [code-conventions.md](code-conventions.md) | `WorkspaceStore`、文件协调、iCloud的写入许可和冻结状态、会话按窗口的状态、预览前端的资源布局等 |

## 重构编号

借鉴VS Code的重构，各项都已实施，规则写在对应的几篇里。代码注释、用例和提交说明里还留着当时的编号：

| 编号 | 规则在哪 |
| --- | --- |
| R1、R1b | [设置与收藏同步](icloud-and-sync.md#设置与收藏同步) |
| R2 | [会话和会话池](code-conventions.md#会话和会话池) |
| R3、R4 | [本地备份与恢复](sessions-and-saving.md#本地备份与恢复)、[会话去留](sessions-and-saving.md#会话去留) |
| R5、G1 | [保存](sessions-and-saving.md#保存) |
| R6 | [外部移动与文件变化通道](sessions-and-saving.md#外部移动与文件变化通道)、[路径身份](file-operations.md#文件名) |
| R8 | [弹窗和横幅](dialogs-and-notices.md) |
| R9 | [各份数据齐不齐](index-and-mounts.md#各份数据齐不齐) |
| R11 | [iCloud整块冻结与恢复](sessions-and-saving.md#icloud整块冻结与恢复) |
| G2、G3 | [文件协调](code-conventions.md#文件协调)、[外部文件夹的挂载表](index-and-mounts.md#外部文件夹的挂载表) |
| S4 | [预览前端](code-conventions.md#预览前端) |

R7、R10取消了，编号不再用。注释里的「决定N」「审查NN」「施工细则」是当时的决定表、构建39的审查报告和施工文档，都已删掉，以注释里写的内容为准。设计的来源见[调研笔记](../../research/vscode-document-model.md)。

## 界面用词

- 说「保存」，不换成「存储」。说「更改」不说「改动」：「未保存的更改」「保存更改」「放弃更改」。代码注释、日志、文档里叙述性的「改动」不改。
- 口吻照系统App：句子短，用「无法」「尚未」「已被移动或删除」「不可用」，不说「存不进」「用不了」「打不开」；要用户点按钮时说「轻点“…”」。
- 轻提示一句话说完，不带句号，中间用逗号；正在做的用「…」收尾。同一件事只有一种说法（作者定）：
  - 找不到：「找不到“X”，可能已被移动或删除」，iCloud里的说「可能尚未从iCloud同步，或已被删除」。
  - 写不进：「无法……，请检查磁盘空间或权限后重试」。读不出：「无法读取……，请稍后重试」。
  - 没做成的说「未……」：「未转换」「未覆盖」「未粘贴图片」。
  - 横幅、提示框、卡片里的说明是完整的句子，照旧带句号。横幅改用轻提示说时，用它自己的短句（`WindowNotice.brief`）。
- 斟酌另存的副本文件名也照这条：「原名 (未保存的更改 时间)」（`MarkdownCore.BackupFileName.unsavedCopy`）。以前存下的「未保存的改动」不改名。

## 未定

- iCloud冻结、恢复的横幅和灰显的文件树，后台错误的横幅，转UTF-8的确认框：没有作者定稿的记录，现在的样子以代码为准。
- 恢复备份的横幅，「“X”的原文件不可用」补救框，换号、备份写不进、备份认不出的提示：用词随英文本地化一起定（作者定），现用文案在代码里。
- 冻结要不要加缓冲，等真机数字：冷启动到接上iCloud要多久（这段时间iCloud的页只读）；账号标识会不会短暂读不出、多久一次（会的话就会误冻结，要点一次「重新载入」）。

## 已知问题

都在[已知问题与观察项](../../known-issues.md)，这里不另记。

真机要验的都在斟酌的iCloud文件夹里的`MDMdE 未来文档/真机清单.md`，没勾的都没有在真机上验证过。
