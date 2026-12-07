# MDMdE・Mr. Drinking’s Markdown Editor・斟酌的工作文件夹

一个面向写作的、原生的、纯 Markdown 编辑器：工作区是一个文件夹，内置 Git，界面参照 Safari 的标签页。
形态上最接近 Android 的 Xed-Editor（文件树、标签页、全局工具），但只做 Markdown，且为写作而不是为写代码设计。

阶段 0（原型验证）已于 2026-12-07 通过：七个实验、一个已通过测试的逻辑包、一份决策记录。下一步是阶段 1 的正式工程，
从哪里开始见 `docs/roadmap.md`。名称、包名的约定见 `docs/naming.md`。

## 已经定下的事

| 事项 | 结论 |
| --- | --- |
| 名称 | Mr. Drinking's Markdown Editor，简称 MDMdE；中文区叫「斟酌」。包名 `io.github.mr-drinking.mdmde` |
| 终端 | 不做 |
| 工程起点 | 全新工程，按需借鉴 FSNotes（MIT）里的格式化逻辑 |
| 最低系统 | iOS / iPadOS 27.2（ADR-008） |
| 编辑器内核 | 系统的 `UITextView` 加 TextKit 2（ADR-001） |
| 主界面 | Safari 式标签页，纯 SwiftUI 优先；作者真机试用后定稿（ADR-006，设计见 `docs/safari-tabs.md`） |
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
│   ├── roadmap.md            三个阶段、过关标准、阶段 0 收尾清单
│   └── research/             七份调研原始笔记（英文，带全部来源）
├── Packages/
│   └── MarkdownCore/         纯 Swift 逻辑包：强调定界规则、表格对齐、列表续行、字数统计、
│                             UTF-8 与 LF、大纲、语义化样式参数、代码块范围。已通过 44 个单元测试
├── spikes/
│   ├── 01-editor-textkit2/   编辑器内核原型（已定案，ADR-001）
│   ├── 02-preview-web/       预览管线（已实测通过，iPhone 真机已复核）
│   ├── 03-language-service/  链接补全与改名同步引用（已实测通过，iPhone 真机已复核）
│   ├── 04-libgit2-build/     libgit2 的 iOS 构建脚本与克隆测试 App（模拟器和 iPhone 上都能克隆）
│   ├── 05-tabs-ui/           主界面原型（设计已定稿，原型冻结）
│   ├── 06-device-bench/      真机复核宿主：在真机上量预览管线与语言服务
│   └── 07-sidebar-compare/   侧边栏三种原生写法的对照（不再继续）
├── samples/                  测试文档：全特性样例、CJK 强调用例、10 万字长文
└── scripts/                  生成长文、生成强调规则的对照用例、Mac 上的一键准备
```

## 验证状态

这个文件夹最初是在一台没有 Xcode 的 Linux 机器上准备的，所以要分清哪些跑过、在哪里跑的。

| 部分 | 状态 |
| --- | --- |
| `Packages/MarkdownCore` | 最初用 Swift 6.4.3 在 Linux 上编译通过；2026-12-07 在 Mac 上 44 个单元测试全部通过。「加粗遇到中文标点」的判定与 markdown-it 的 2,112 个实际渲染结果完全一致 |
| `spikes/02-preview-web` | 已在无头 Chromium 里实测：功能覆盖、中文不做斜体、过滤、滚动同步、长文耗时全部通过。2026-12-06 在 iPhone 13 mini（iOS 27.3）的 WKWebView 里复核通过（实验 06，ADR-003） |
| `spikes/03-language-service` | 已在 V8 和真正的 JavaScriptCore（关闭 JIT）里实测通过。2026-12-06 在 iPhone 13 mini 的 App 里复核通过（实验 06，ADR-004） |
| `spikes/01-editor-textkit2` | 2026-12-06 在 iPad Pro 12.9 英寸（第 5 代，iPadOS 27.3 测试版）上验证了长文和长段落里的拼音输入、行高、代码圆角、光标，编辑器内核定案（ADR-001）。其余题目大部分在模拟器上答过；2026-12-07 作者确认真机项早已测完，没有问题 |
| `spikes/05-tabs-ui` | 2026-12-07 第四轮改为纯 SwiftUI 优先，Xcode 27.2 构建通过，模拟器上走通；作者在真机上试用后，主界面设计定稿（ADR-006）。原型冻结，不再修改 |
| `spikes/03-language-service/host-swift` | 已编进实验 06，在 iPhone 13 mini 上运行通过 |
| `spikes/04-libgit2-build` | 2026-12-06 脚本一次构建成功；测试 App 在 iOS 27.2 模拟器上用 HTTPS 克隆 GitHub、Gitee 通过，凭据回调会被调用；可执行文件增加约 1 MB。2026-12-07 在 iPhone 13 mini 上跑了三轮：GitHub 每轮都能克隆，Gitee 有两轮 TLS 握手被中途断开（ADR-005） |
| `spikes/06-device-bench` | 2026-12-06 在 iPhone 13 mini（iOS 27.3）上跑完预览页和语言服务页，结果写进 ADR-003、ADR-004；iPad 不再单独跑 |
| `spikes/07-sidebar-compare` | 三种侧边栏写法的对照，留作参考。主界面已定用 `NavigationSplitView`（ADR-006），不再继续 |

## 现在到哪一步

阶段 0（原型验证）已于 2026-12-07 通过，下一步是阶段 1 的正式工程。各项决策的状态、推迟到后面阶段的事，
以及阶段 1 从哪里开始，见 `docs/roadmap.md`。

新机器上先跑一遍准备脚本，它会检查工具并重跑已通过的测试：

```bash
./scripts/bootstrap.sh
```

每个实验的 README 开头都列了「要回答的问题」，可以直接当作任务书交给编码代理。

## 还需要你决定的事

这些不妨碍阶段 1 开工，首次上架前要定完；括号里是目前采用的默认。

1. iPhone 与 iPad 谁优先（两种形态同时做原型，iPad 先打磨）。
2. 预览默认怎么打开（现在的设计是在同一个标签页里切换，设置里可改成新标签页或宽屏并排，见 `docs/scope.md`）。
3. Git 的范围：要不要分支切换与逐块的冲突解决（首版单分支同步，冲突时逐文件选择保留哪一方）。
   实验 05 的 Git 标签页原型已经画了分支切换、储藏和逐块解决冲突，比这里的默认多，阶段 2 开工前要对齐。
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
