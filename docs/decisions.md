# 技术决策记录

每个决定一个文件，放在`docs/decisions/`。事实与来源见`docs/research/`。

## 怎么写

- **只写现在有效的规则。**改决定就改原文，被取代的当场删掉；不追加带日期的「补」。为什么改、改了哪些代码、怎么验证的，写在提交说明里，历史用`git log -p`查。
- 一个文件要能一次读完：超过约一万五千字就按主题拆成几篇（像ADR-007那样放进一个文件夹，`README.md`做入口）。
- 写结论、不变量、失败情况、还没验证的。代码里已经写清的细节（函数怎么实现、界面的整句文字）不抄过来，写类型或函数名让人去找。
- 同一个决定只存一处。重构期间待实施的决定在交接目录`~/Downloads/MDMdE-重构交接/决定.md`，这里只写已实施的现状，会被取代的在原处标「将被Rx取代」。
- 新决定写明：结论、依据、还要验证什么。标「已定」的是作者做出的决定；标「待实验」的，做完对应实验再填结果。
- 2026-12-19以前所有ADR都在这一个文件里，ADR-007按日期追加了41条「补」。那份完整记录在`git show 0dbf216:docs/decisions.md`，只供查证。

## 目录

| 编号 | 决定 | 文件 |
| --- | --- | --- |
| ADR-001 | 编辑器内核：UITextView + TextKit 2（已定） | [001-editor-textkit2.md](decisions/001-editor-textkit2.md) |
| ADR-002 | 高亮与语义化样式：段落级、只影响显示（已定） | [002-semantic-styling.md](decisions/002-semantic-styling.md) |
| ADR-003 | 预览管线：WKWebView里的markdown-it（已验证） | [003-preview-pipeline.md](decisions/003-preview-pipeline.md) |
| ADR-004 | 链接语言服务的运行环境：JSContext（已验证） | [004-language-service.md](decisions/004-language-service.md) |
| ADR-005 | Git：libgit2，首版只做HTTPS（已定方向） | [005-git-libgit2.md](decisions/005-git-libgit2.md) |
| ADR-006 | 主界面与标签页：纯SwiftUI优先 + Safari式总览（已定） | [006-main-ui-tabs.md](decisions/006-main-ui-tabs.md) |
| ADR-007 | 工作区与文件（分六篇：打开与工作区、会话与保存、文件操作、iCloud与同步、文件索引与挂载、代码约定） | [007-workspace/](decisions/007-workspace/README.md) |
| ADR-008 | 最低系统：只支持iOS / iPadOS 27.2及以后（已定） | [008-minimum-os.md](decisions/008-minimum-os.md) |
| ADR-009 | 许可证：GPL-3.0-only（已定；分五篇：依赖与许可证、第三方声明、App Store与贡献者条款、品牌与提醒、合规待办） | [009-license/](decisions/009-license/README.md) |
| ADR-010 | 不做终端（已定） | [010-no-terminal.md](decisions/010-no-terminal.md) |
| ADR-011 | 命名（已定） | [011-naming.md](decisions/011-naming.md) |
| ADR-012 | 编辑器的功能按模块组织（已定） | [012-editor-modules.md](decisions/012-editor-modules.md) |
| ADR-013 | 中文不做斜体（已定） | [013-no-cjk-italic.md](decisions/013-no-cjk-italic.md) |
| ADR-014 | Swift 6语言模式（已定） | [014-swift6.md](decisions/014-swift6.md) |

ADR-003、ADR-008、ADR-009还各有两三条带日期的补记，没按「只写现行规则」整理过，读的时候留意后面的补记可能改了前面的说法。
