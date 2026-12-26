# MDMdE・Mr. Drinking’s Markdown Editor・斟酌

一个面向写作的、iOS / iPadOS 原生纯 Markdown 编辑器：工作区是普通文件夹，主界面参照 Safari 的标签页，支持 GFM 实时预览，并计划在后续阶段内置 Git（libgit2）。不做终端。

当前处于**阶段 1（写作核心，v0.5.x）**，正式工程已可构建并已开始在 TestFlight 测试；完整路线图见 `docs/roadmap.md`，范围与对照见 `docs/scope.md`，技术决策见 `docs/decisions.md`，命名约定见 `docs/naming.md`。

## 当前功能（阶段 1）

- **模块化 TextKit 2 编辑器**：文本存储只放纯文本，样式只加在显示层；段落级高亮与语义化样式、与 GitHub 一致的 CJK 强调定界与内联 HTML 强调标签显示、中文不做斜体、行号每篇文稿单独开关（开行号时标题不放大）、列表续行与缩进、表格对齐、格式栏、系统查找替换、编辑菜单打开链接、图片与音视频/文件粘贴拖入并归档到附件文件夹。
- **文件夹工作区与 iCloud 同步**：直接打开本机或「文件」App 里的文件夹，接入专属 iCloud 云盘容器（平铺顶级文件夹，支持 `.icloud` 占位符按需下载、`NSMetadataQuery` 实时监听与通用偏好/iCloud 个人收藏跨设备同步）；每篇文稿独立排队自动保存，写入前核对原件内容，检测外部修改与只读原件冲突；工作区内的文件原地打开，工作区外的单文件自动导入默认新建位置。在斟酌里改名或移动时，编辑页与预览页跟随原稿。在「文件」App或其他设备上移动文稿后，旧页保留全文、只读，可另存副本。新位置仍可用时，点「打开新位置」查看原件。iCloud 未登录、换了账号或不可用时，打开的 iCloud 文稿留在原处、只读，恢复后点「重新载入」。
- **文稿恢复与个人收藏**　关掉窗口不会放弃未保存的更改。停笔约1秒和进入后台时，斟酌会在本机备份未保存的更改。重新打开时恢复到原标签页。原件已变会提示冲突，原件不可用时可另存副本。保存失败、下载失败这类后台问题用横幅提示，不打断写作。个人收藏按收藏时间排列并记住文件夹图标；设置与收藏跨设备同步时每项一个键、三方合并，不等 iCloud 连接好。
- **Safari 式标签页与主界面**：常驻文件面板（窄屏）/ 系统侧边栏（宽屏）、顶栏随滚动连续收成小胶囊、标签页总览（页面缩进卡片、从卡片放大，可拖动重排）、起始页、大纲与字数统计、写链接时补全文件和标题、断链检查与反向链接。
- **GFM 预览**：离线 `WKWebView` 管线（markdown-it、MathJax 4 + NewCM 字体、去掉 ELK 的 Mermaid、highlight.js、DOMPurify）；宽屏与横屏默认左右并排，双向滚动同步；竖屏在编辑和预览之间切换。

**阶段 1 待补项**：链接（改名同步引用）、iPhone Duo 适配与英文本地化。

**阶段 2 计划**：内置 Git（libgit2，HTTPS 克隆/提交/推送/拉取/分支/储藏/逐块冲突解决/词级 Diff/SSH 签名）。

## 本地构建与测试

### 环境要求

- macOS 与带 iOS / iPadOS 27.2 及以上 SDK 的 Xcode（当前使用 Xcode 27.3）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）
- Node.js（运行模拟器测试脚本、前端构建和脚本测试时需要）

### 构建正式工程

工程由 `project.yml` 生成，不要手改 `.xcodeproj`：

```bash
xcodegen generate
xcodebuild -scheme MDMdE -destination 'generic/platform=iOS Simulator' build
```

如需装到真机，在 `Config/Signing.local.xcconfig`（不进仓库）里写一行自己的团队 ID：

```xcconfig
DEVELOPMENT_TEAM = 你的团队ID
```

如果使用免费个人团队在真机自构建（不支持 iCloud 权限），在同一文件追加一行 `CODE_SIGN_ENTITLEMENTS =` 即可关闭 iCloud 权限正常构建。

公开仓库不包含官方 App 图标和品牌素材（`Config/Branding/` 不入库，详见 `TRADEMARKS.md`），默认构建不附带图标，不影响编译与运行。

### 运行测试

```bash
# 纯逻辑包并行测试。完整随机序列把 quick 换成 full
./scripts/test-core.sh quick

# 核对预览产物并跑WebKit回归。首次运行需在安装依赖后执行npx playwright install webkit
(cd Web/Preview && npm ci && node build.mjs --check && npm test)

# 链接语言服务构建与测试（V8 无宿主环境 + macOS JavaScriptCore 关 JIT）
(cd spikes/03-language-service && npm ci && node build.mjs && node test/bare-vm.test.mjs 1000)
```

模拟器分组、真机检查和全量验收的命令见[测试与验收](docs/testing.md)。更新预览产物的步骤见[预览前端](Web/Preview/README.md)。`./scripts/bootstrap.sh`检查工具、运行逻辑包和语言服务测试，并核对第三方声明、预览产物和语言服务产物。WebKit回归单独运行。

## 关键设计决定

| 事项 | 结论 |
| --- | --- |
| 名称与包名 | Mr. Drinking's Markdown Editor（MDMdE），中文区叫「斟酌」；包名 `io.github.mr-drinking.mdmde` |
| 最低系统 | iOS / iPadOS 27.2（ADR-008），Swift 6 语言模式（ADR-014） |
| 编辑器内核 | `UITextView` + TextKit 2，功能按模块拆分（ADR-001、ADR-012） |
| 渲染与排版 | 与 GitHub 的强调规则保持一致；中文不做斜体（ADR-013）；不在源文件中插入中西文空格，交由系统排版与预览 CSS 处理；开启行号时标题不放大 |
| 预览 | 离线 markdown-it + MathJax 4.1.3 + Mermaid（剔除 ELK）+ highlight.js + DOMPurify（ADR-003）；宽屏和手机横屏默认左右并排双向滚动同步 |
| 剪贴板 | 关闭行号（写作模式）默认复制富文本，开启行号（源码模式）默认复制 Markdown 源码（ADR-007） |
| Git（阶段 2） | `libgit2`，首版只做 HTTPS（Secure Transport），GitHub 设备码登录、其余平台令牌登录；SSH 放后续版本（ADR-005） |
| 终端 | 不做（ADR-010） |
| 开源许可 | `GPL-3.0-only`（`LICENSE`），附 `libgit2` 链接例外（`LINKING-EXCEPTION.md`）与品牌保留（`TRADEMARKS.md`） |
| 第三方依赖 | 严格按 `AGENTS.md` 第 5 条白名单校验，构建时自动生成第三方声明并在 App 内「设置 → 关于斟酌 → 法律信息」展示（ADR-009） |
| 官方发行与贡献 | 官方 App 将通过 Apple 分发渠道免费或收费发布（`APP_STORE.md`）；接受外部贡献，须同意 `CONTRIBUTING.md` 中的贡献者条款第 1.1 版 |

## 仓库结构

```
MDMdE/
├── README.md                 本文件
├── AGENTS.md                 给人和编码代理的工程约定
├── LICENSE                   GPLv3 全文（项目限定仅第 3 版，GPL-3.0-only）
├── LINKING-EXCEPTION.md      GPLv3 第 7 条附加许可：允许与 libgit2 链接
├── APP_STORE.md              App Store 上架政策：只许官方 App，别人先来问
├── TRADEMARKS.md             名称、图标及其他品牌素材：不随 GPL 授权
├── CONTRIBUTING.md           参与贡献：贡献者条款（第 1.1 版）与工程约定
├── project.yml               正式工程定义，由 XcodeGen 生成 MDMdE.xcodeproj
├── .github/                  PR 模板与贡献者条款签署工作流
├── App/                      正式工程：源码、资源（含隐私清单）、单元测试与界面测试
├── Config/                   签名配置（团队 ID 放不入库的 Signing.local.xcconfig；品牌素材不入库）
├── Packages/
│   └── MarkdownCore/         纯 Swift 逻辑包（无 UIKit 依赖）：强调规则、行内解析、格式切换、表格、
│                             列表按键、字数统计、编码归一化、大纲、代码块范围、富文本复制、工作区路径、
│                             文稿会话与会话池、设置与收藏同步、附件规则、顶栏滚动模型与法律信息整理，带单元测试
├── docs/
│   ├── naming.md             名称、副标题、包名的约定
│   ├── scope.md              范围，与妙言、Xed-Editor的对照
│   ├── decisions.md          技术决策目录与写法（每项一个文件，在 decisions/ 里）
│   ├── pitfalls.md           系统框架与依赖里踩过的坑的目录
│   ├── pitfalls/             按区域分篇的坑（编辑器排版、键盘、文件、Swift 与系统接口等）
│   ├── known-issues.md       已知问题与观察项
│   ├── testing.md            日常测试与全量验收
│   ├── roadmap.md            三个阶段与上架计划
│   ├── safari-tabs.md        主界面与 Safari 式标签页设计
│   ├── feature-backlog.md    后续功能排期
│   ├── paper-lessons.md      参考文章要点
│   └── research/             调研原始笔记（英文，含来源）
├── Web/Preview/              正式预览前端、构建脚本、测试、第三方声明和可直接打包的dist/
├── spikes/                   阶段0及界面对比实验（01–08，实验02仅保留迁移说明）
├── samples/                  测试文档：全特性样例、CJK 强调用例、10 万字长文、公式与图表
└── scripts/                  工具脚本、第三方声明生成器与上游补齐的许可证全文
```

## 许可与署名

© 2026 Mr. Drinking。代码以 `GPL-3.0-only` 发布，全文见 `LICENSE`，`libgit2` 链接例外见 `LINKING-EXCEPTION.md`；App Store 分发政策见 `APP_STORE.md`，名称与品牌素材保留见 `TRADEMARKS.md`。参与贡献见 `CONTRIBUTING.md`。
