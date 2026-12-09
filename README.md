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
| 形态优先 | iPhone 先打磨，iPad 跟进；iPhone Duo 展开后的布局算在 iPhone 这边（2026-12-08） |
| 预览 | 宽屏默认左右并排，窄屏在同一个标签页里切换；长按 `👁` 临时换方式（ADR-006，2026-12-08） |
| 编辑器里的链接 | 点按、长按都不打开，方便修改；要打开时用编辑菜单里的「打开链接」（ADR-008，2026-12-08） |
| 汉字字形 | 跟随系统语言，不给文档标语言（ADR-002，2026-12-08） |
| 剪贴板 | 关闭行号（写作模式）默认复制富文本，开启行号（源码模式）默认复制 Markdown 源码；公式按干净可读格式导出不带 KaTeX 样式依赖（ADR-007，2026-12-08 改定） |
| Git 连接 | 首版只做 HTTPS，用系统的 Secure Transport；SSH 放到后续版本。网页登录只做 GitHub（设备码登录，App 里不放密钥），其余平台用令牌（ADR-005，2026-12-08） |
| Git 首版范围 | 照实验 05 的原型做全：分支切换与合并、储藏、逐块解决冲突、标签（ADR-005，2026-12-08） |
| Apple 智能 | 作者的两台设备都用不了；提交说明生成排到 Git 功能的最后，做成可缺省 |
| 开源许可证 | `GPL-3.0-only`（附 `libgit2` 链接例外，见 `LINKING-EXCEPTION.md`） |
| 第三方依赖 | 许可证限于 `AGENTS.md` 第 5 条的白名单；`libgit2` 内含的 xdiff 是唯一的 LGPL 例外；预览页打包 Mermaid 时去掉 Eclipse ELK（EPL），指定 ELK 排版的图改用默认排版；第三方声明由构建脚本生成，随 App 附带，在设置的「法律信息」页查看（ADR-009，2026-12-09；页面还没在模拟器上验收） |
| 外部贡献 | 接受；贡献者须同意 `CONTRIBUTING.md` 里的贡献者条款（第 1.1 版）：贡献按 `GPL-3.0-only` 发布，另授权维护者通过 Apple 的分发渠道免费或收费分发；收第一份外部 PR 之前启用签署机器人（ADR-009，2026-12-08） |
| App Store 上架 | 只许官方 App；别人想上架分支，先开 issue 来问，个案书面许可（`APP_STORE.md`，2026-12-08） |
| 名称与品牌素材 | 名称、App 图标及其他品牌素材不随 GPL 授权；修改版须换名换图标，任何构建要用这些名称或官方图标都须书面许可（`TRADEMARKS.md`，2026-12-08） |
| 行号与标题 | 开启行号时标题不放大，只加粗着色；关闭行号时按级别放大 |
| 中文斜体 | 不做：编辑器和预览里汉字都保持直立，西文照常变斜；选中纯中文点斜体按钮，照常插入标记（2026-12-08） |
| 中西文间距 | 不插入空格，交给系统排版和预览的样式表 |
| HTML 强调标签 | `<strong>`、`<em>`、`<del>` 这类 GitHub 会渲染的标签，编辑器里照样显示粗体、斜体、删除线，标签本身变淡 |
| Swift 语言模式 | Swift 6；App 默认在主线程运行，逻辑包不设默认隔离（ADR-014） |
| 发行 | 开源，同时在 App Store 收费；用个人开发者账号，商店的卖家名是法定姓名，作者署名仍写 Mr. Drinking；首发就上中国大陆区和欧盟区：中国大陆区上架前办好 ICP 备案，欧盟区申报经营者身份、公开联系方式，界面做本地化（2026-12-09，见 `docs/roadmap.md`） |
| 开发方式 | AI 编码代理写代码，一人把关验收；作者本人的提交署名 Mr. Drinking，代理写的提交保留代理的署名（ADR-009，2026-12-08） |

## 文件夹结构

```
MDMdE/
├── README.md                 本文件
├── AGENTS.md                 给编码代理的工程约定
├── LICENSE                   GPLv3 全文（项目限定仅第 3 版，GPL-3.0-only）
├── LINKING-EXCEPTION.md      GPLv3 第 7 条附加许可：允许与 libgit2 链接
├── APP_STORE.md              App Store 上架政策：只许官方 App，别人先来问
├── TRADEMARKS.md             名称、图标及其他品牌素材：不随 GPL 授权
├── CONTRIBUTING.md           参与贡献：贡献者条款（第 1.1 版）与工程约定
├── project.yml               正式工程定义，XcodeGen 由它生成 MDMdE.xcodeproj（不手改 .xcodeproj）
├── .github/                  PR 模板（含贡献者许可显式勾选确认）
├── App/                      正式工程：源码、资源（含隐私清单）、界面测试
├── Config/                   签名配置；团队 ID 放在不进仓库的 Signing.local.xcconfig
├── docs/
│   ├── paper-lessons.md      Paper 三篇文章的要点，以及对本项目的影响
│   ├── naming.md             名称、副标题、包名的约定
│   ├── scope.md              范围：逐项需求的做法与状态，与 Xed-Editor 的对照
│   ├── decisions.md          十四项技术决策：结论、依据、待验证的问题
│   ├── feature-backlog.md    值得加入的功能，按性价比排序
│   ├── safari-tabs.md        主界面与 Safari 式标签页：设计、Safari 的行为拆解、照做的办法
│   ├── roadmap.md            三个阶段、过关标准、阶段 0 收尾清单
│   ├── audit-v0.1.3.md       v0.1.3 的审计：模拟器逐屏检查与代码审查，下一版照它的清单改
│   ├── audit-legal-v0.1.3.md v0.1.3 的法律与许可审计；后续处理见 ADR-009
│   └── research/             七份调研原始笔记（英文，带全部来源）
├── Packages/
│   └── MarkdownCore/         纯 Swift 逻辑包：强调定界规则、行内扫描与段落索引、格式栏切换、表格对齐、
│                             列表续行、字数统计、UTF-8 与 LF、大纲、语义化样式参数、代码块范围、富文本复制、
│                             工作区路径与浏览历史、法律信息页的文本整理。带单元测试，见下面的「验证状态」
├── spikes/
│   ├── 01-editor-textkit2/   编辑器内核原型（已定案，ADR-001）
│   ├── 02-preview-web/       预览管线（已实测通过，iPhone 真机已复核）
│   ├── 03-language-service/  链接补全与改名同步引用（已实测通过，iPhone 真机已复核）
│   ├── 04-libgit2-build/     libgit2 的 iOS 构建脚本与克隆测试 App（模拟器和 iPhone 上都能克隆）
│   ├── 05-tabs-ui/           主界面原型（设计已定稿，原型冻结）
│   ├── 06-device-bench/      真机复核宿主：在真机上量预览管线与语言服务
│   └── 07-sidebar-compare/   侧边栏三种原生写法的对照（不再继续）
├── samples/                  测试文档：全特性样例、CJK 强调用例、10 万字长文
└── scripts/                  生成长文、生成强调规则的对照用例、生成第三方声明（npm 包里没带的许可证全文
                              放在 third-party-licenses/）、Mac 上的一键准备
```

## 验证状态

这个文件夹最初是在一台没有 Xcode 的 Linux 机器上准备的，所以要分清哪些跑过、在哪里跑的。

| 部分 | 状态 |
| --- | --- |
| `Packages/MarkdownCore` | 最初用 Swift 6.4.3 在 Linux 上编译通过；2026-12-07 在 Mac 上 44 个单元测试全部通过，2026-12-09 在 Linux（Swift 6.2）上 88 个全部通过。「加粗遇到中文标点」的判定与 markdown-it 的 2,112 个实际渲染结果完全一致 |
| `spikes/02-preview-web` | 已在无头 Chromium 里实测：功能覆盖、中文不做斜体、过滤、滚动同步、长文耗时全部通过。2026-12-06 在 iPhone 13 mini（iOS 27.3）的 WKWebView 里复核通过（实验 06，ADR-003）。2026-12-09 去掉 ELK 后在无头 Chromium 里重跑通过，指定 ELK 排版的 Mermaid 图都改用默认排版 |
| `spikes/03-language-service` | 已在 V8 和真正的 JavaScriptCore（关闭 JIT）里实测通过。2026-12-06 在 iPhone 13 mini 的 App 里复核通过（实验 06，ADR-004） |
| `spikes/01-editor-textkit2` | 2026-12-06 在 iPad Pro 12.9 英寸（第 5 代，iPadOS 27.3 测试版）上验证了长文和长段落里的拼音输入、行高、代码圆角、光标，编辑器内核定案（ADR-001）。其余题目大部分在模拟器上答过。2026-12-08 逐项核对：真机清单里除第 14、16 题外都看过；清单外的第 7、13 题也没试，这四题阶段 1 在正式工程里看 |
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

暂时没有。原来列的九项 2026-12-08 都定了，结论写进上面「已经定下的事」和对应的文档。

## 相关文档

可行性报告（在线文档）：<https://claude.ai/artifact/JWFKsHuduiYcS4LYckTXCQ>

报告从 2026-12-05 起不再更新。之后的决定（Paper 第一、三篇的要点，中文不做斜体等）只记在这个文件夹里，两者不一致时以文件夹为准。

© 2026 Mr. Drinking。代码以 `GPL-3.0-only` 发布，全文见 `LICENSE`，`libgit2` 链接例外见 `LINKING-EXCEPTION.md`；App Store 上架政策与贡献许可见 `APP_STORE.md`，名称与品牌素材见 `TRADEMARKS.md`。参与贡献见 `CONTRIBUTING.md`。
