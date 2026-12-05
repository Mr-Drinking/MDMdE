# MDMdE · Mr. Drinking's Markdown Editor（斟酌）· 工作文件夹

一个面向写作的、原生的、纯 Markdown 编辑器：工作区是一个文件夹，内置 Git，界面参照 Safari 的标签页。
形态上最接近 Android 的 Xed-Editor（文件树、标签页、全局工具），但只做 Markdown，且为写作而不是为写代码设计。

这个文件夹的用途是**今天就能开始验证关键技术选择**：五个实验、一个已通过测试的逻辑包、一份待填结论的决策记录。
名称、包名的约定见 `docs/naming.md`。

## 已经定下的事

| 事项 | 结论 |
| --- | --- |
| 名称 | Mr. Drinking's Markdown Editor，简称 MDMdE；中文区叫「斟酌」。包名 `io.github.mr-drinking.mdmde` |
| 终端 | 不做 |
| 工程起点 | 全新工程，按需借鉴 FSNotes（MIT）里的格式化逻辑 |
| 最低系统 | 只支持 iOS / iPadOS 27 |
| Git 连接 | 首版只做 HTTPS，用系统的 Secure Transport；SSH 放到后续版本 |
| 开源许可证 | GPLv3 |
| 行号与标题 | 开启行号时标题不放大，只加粗着色；关闭行号时按级别放大 |
| 中文斜体 | 不做：编辑器和预览里汉字都保持直立，西文照常变斜 |
| 中西文间距 | 不插入空格，交给系统排版和预览的样式表 |
| HTML 强调标签 | `<strong>`、`<em>`、`<del>` 这类 GitHub 会渲染的标签，编辑器里照样显示粗体、斜体、删除线，标签本身变淡 |
| Swift 语言模式 | Swift 6；App 默认在主线程运行，逻辑包不设默认隔离（ADR-014） |
| 发行 | 开源，同时在 App Store 收费 |
| 开发方式 | AI 编码代理写代码，一人把关验收 |

## 文件夹结构

```
MDMdE/
├── README.md                 本文件
├── CLAUDE.md                 给编码代理的工程约定
├── LICENSE                   GPLv3 全文
├── docs/
│   ├── paper-lessons.md      Paper 三篇文章的要点，以及对本项目的影响
│   ├── naming.md             名称、副标题、包名的约定
│   ├── scope.md              范围：逐项需求的做法与状态，与 Xed-Editor 的对照
│   ├── decisions.md          十四项技术决策：结论、依据、待验证的问题
│   ├── feature-backlog.md    值得加入的功能，按性价比排序
│   ├── safari-tabs.md        主界面与 Safari 式标签页：设计、Safari 的行为拆解、照做的办法
│   ├── roadmap.md            三个阶段与过关标准
│   └── research/             六份调研原始笔记（英文，带全部来源）
├── Packages/
│   └── MarkdownCore/         纯 Swift 逻辑包：强调定界规则、表格对齐、列表续行、字数统计、
│                             UTF-8 与 LF、大纲、语义化样式参数。已通过 29 个单元测试
├── spikes/
│   ├── 01-editor-textkit2/   编辑器内核原型（需要 Xcode）        ← 最先做
│   ├── 02-preview-web/       预览管线（已实测通过）
│   ├── 03-language-service/  链接补全与改名同步引用（已实测通过）
│   ├── 04-libgit2-build/     libgit2 的 iOS 构建脚本与克隆测试 App（模拟器上已跑通）
│   └── 05-tabs-ui/           标签页交互原型（需要 Xcode）
├── samples/                  测试文档：全特性样例、CJK 强调用例、10 万字长文
└── scripts/                  生成长文、生成强调规则的对照用例、Mac 上的一键准备
```

## 验证状态

这个文件夹是在一台没有 Xcode 的 Linux 机器上准备的，所以要分清哪些跑过、哪些没有。

| 部分 | 状态 |
| --- | --- |
| `Packages/MarkdownCore` | 已用 Swift 6.4.3 在 Linux 上编译并通过 29 个单元测试，在 Mac（Swift 6.4.2）上同样通过。「加粗遇到中文标点」的判定与 markdown-it 的 2,112 个实际渲染结果完全一致 |
| `spikes/02-preview-web` | 已在无头 Chromium 里实测：功能覆盖、中文不做斜体、过滤、滚动同步、长文耗时全部通过 |
| `spikes/03-language-service` | 已在 V8 和真正的 JavaScriptCore（关闭 JIT）里实测通过 |
| `spikes/01-editor-textkit2` | 2026-12-06 在 iPad Pro 12.9 英寸（第 5 代，iPadOS 27.3 测试版）上验证了长文和长段落里的拼音输入、行高、代码圆角、光标，编辑器内核定案（ADR-001）。实验的其余题目待测，iPhone 未测 |
| `spikes/05-tabs-ui` | 2026-12-06 按定下的主界面重写，用 Xcode 27.2 构建通过，在 iPhone 18 Pro、iPad Air 11 英寸模拟器上走通。真机未测 |
| `spikes/03/host-swift` | 只通过了语法检查，**没有在 Xcode 里编译过** |
| `spikes/04-libgit2-build` | 2026-12-06 脚本一次构建成功；测试 App 在 iOS 27.2 模拟器上用 HTTPS 克隆 GitHub、Gitee 通过，凭据回调会被调用；可执行文件增加约 1 MB。真机未测 |

## 今天从哪里开始

1. **在 Mac 上跑一遍准备脚本**，它会检查工具并重跑上面已通过的测试：

   ```bash
   ./scripts/bootstrap.sh
   ```

2. **实验 01，编辑器内核。** 这是决定路线的一项，先做。按 `spikes/01-editor-textkit2/README.md` 生成工程，
   让它编译通过，然后在真机上打开「10 万字长文」，用拼音输入法试输入、滚动、开关行号。

3. **实验 05，标签页。** 在 iPad 和 iPhone 模拟器上各看一眼两种形态，判断这套标签页模型顺不顺手。

4. **实验 04，libgit2。** 跑构建脚本，试一次 HTTPS 克隆。

5. **实验 02、03 的真机复核。** 把 `dist/` 放进一个 WKWebView，把 `mdls.js` 放进一个 JSContext，记录耗时。

6. **把结论写进 `docs/decisions.md`。** 每一项都留了「实验后填写」的位置。

每个实验的 README 开头都列了「要回答的问题」，可以直接当作任务书交给编码代理。

## 还需要你决定的事

这些不妨碍今天开始，括号里是目前采用的默认。

1. iPhone 与 iPad 谁优先（两种形态同时做原型，iPad 先打磨）。
2. 预览默认是独立标签页，还是与编辑器并排（独立标签页，iPad 上可并排）。
3. Git 的范围：要不要分支切换与逐块的冲突解决（首版单分支同步，冲突时逐文件选择保留哪一方）。
4. 需要哪些托管平台的网页登录（GitHub；GitLab、Gitee 用令牌）。
5. 是否上架中国大陆区（需要 ICP 备案，先上其他地区）。
6. 手头有没有支持 Apple Intelligence 的非国行设备（没有的话，提交说明生成排到最后）。
7. 是否接受外部贡献（接受的话，要在 GPLv3 之外加一条 App Store 例外，或让贡献者签署协议）。
8. 复制时往剪贴板放什么（只放 Markdown 源码，另设「复制为富文本」。Paper 的做法相反：同时放富文本，
   好处是粘贴到邮件里直接是排好版的文字，代价是粘贴到别的 Markdown 编辑器里会走样）。
9. 中文不做斜体之后，选中纯中文点格式栏的斜体按钮怎么办（照常插入标记，只是本 App 里字形不变）。

## 相关文档

可行性报告（在线文档）：<https://claude.ai/artifact/JWFKsHuduiYcS4LYckTXCQ>

报告从 2026-12-05 起不再更新。之后的决定（Paper 第一、三篇的要点，中文不做斜体等）只记在这个文件夹里，两者不一致时以文件夹为准。

© 2026 Mr. Drinking。以 GPLv3 发布，全文见 `LICENSE`。
