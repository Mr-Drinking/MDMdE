# ADR-009 · 依赖与许可证

[返回ADR-009](README.md)

## 依赖是否兼容（同时满足 GPL-3.0-only 与 App Store 上架）

白名单（SPDX 标识，2026-12-08 按审计放宽并写成标识，`AGENTS.md` 第 5 条）：`MIT`、`ISC`、`BSD-2-Clause`、`BSD-3-Clause`、`Apache-2.0`、`Zlib`、
`BSL-1.0`、`0BSD`、`Unlicense`、`CC0-1.0`、`PSF-2.0`、不带 Exhibit B 的 `MPL-2.0`；字体另可用`OFL-1.1`和GUST字体许可证（GFL，声明记作`LPPL-1.3c`）。

| 依赖 | 许可证 | 能否并入 |
| --- | --- | --- |
| libgit2 | GPLv2-only 加链接例外 | 可以，**须配合 `LINKING-EXCEPTION.md`**（libgit2 自身的链接例外避免它传染宿主，但 GPLv3 第 5(c)/6 条反过来要求对应源码整体按 GPLv3 授权，因此 MDMdE 一侧须按 GPLv3 第 7 条加链接例外；2026-12-08 照自由软件基金会的范本补上「或该库的修改版」） |
| libgit2 内含的 xdiff | `LGPL-2.1-or-later`（其中 `xhistogram.c` 是 BSD-3-Clause，据 Debian 的逐文件清单） | 可以，**唯一的 LGPL 例外**（2026-12-08）。LGPL-2.1 第 3 条允许改按 GPL 使用；第 6 条的重新链接按 6(a) 满足：每个版本公开完整对应源码（含所用 libgit2 的源码和构建脚本）。不改 xdiff，要改就公开改动；第三方声明里放 LGPL-2.1 全文。阶段 2 接入时按 libgit2 1.9.7 源码包的许可说明和 `deps/` 逐个核对 |
| 预览页（`Web/Preview/dist`）：markdown-it 及插件、highlight.js、github-markdown-css、Mermaid 及其依赖（d3、cytoscape、dagre-d3-es、KaTeX、lodash-es、marked、roughjs、dayjs、chevrotain 等） | MIT、ISC、BSD-2-Clause、BSD-3-Clause、Apache-2.0 | 可以。2026-12-13 的构建打进 79 个组件：ISC 32、MIT 31、Apache-2.0 9、BSD-3-Clause 6、BSD-2-Clause 1；同日把 MathJax 的字形另列成两项，共 81 项，多了 LPPL-1.3c（GFL）1、OFL-1.1 1；同日晚些时候把嵌在 MathJax 的 mhchem 扩展里的 mhchemparser（Apache-2.0）单列，共 82 项，Apache-2.0 变成 10。逐个列在`Web/Preview/THIRD-PARTY-NOTICES.md` |
| Eclipse ELK（`elkjs`，Mermaid 的可选排版引擎） | EPL-2.0 OR GPL-3.0-or-later | **不打进 App**（2026-12-08 定，12-09 做完），理由见表下 |
| MathJax（`mathjax@4.1.3`、`@mathjax/mathjax-newcm-font@4.1.3`、`@mathjax/mathjax-mhchem-font-extension@4.1.3`） | 代码 Apache-2.0；字形是 New Computer Modern（GFL，即 LPPL 1.3c），其中部分符号取自 AMS msam10（OFL-1.1） | 可以。GFL 只对字体放行（2026-12-13），字形单独列进第三方声明，见表下 |
| DOMPurify | MPL-2.0 或 Apache-2.0 | 可以（选用 Apache-2.0，避免 MPL 文件级 copyleft 义务） |
| 语言服务（`spikes/03-language-service/dist/mdls.js`，还没接进 App）：vscode-markdown-languageservice、vscode-languageserver 系列、markdown-it、node-html-parser、css-select 等 | MIT、BSD-2-Clause、ISC | 可以。27 个组件，列在 `dist/THIRD-PARTY-NOTICES.md`。`boolbase@1.0.0`、`@vscode/l10n@0.0.18` 的 npm 包没带许可证全文，2026-12-09 从上游仓库取来，放在 `scripts/third-party-licenses/` |
| FSNotes、Runestone、SwiftTerm | MIT | 可以（目前只参考做法，没有搬代码；审计时抽查过，没有逐一比对） |
| Chromium iOS 的全屏模型（`ios/chrome/browser/fullscreen/ui_bundled/fullscreen_model.mm`、`legacy_fullscreen_mediator.mm`，2026-12-10 主干） | BSD-3-Clause | 可以（2026-12-10，作者要求顶栏收起照抄 Chrome）。移植成 Swift：`MarkdownCore/ScrollChromeModel.swift`，源文件头保留 Chromium 的版权声明和许可证全文；以二进制分发时的声明放在 App 的「设置 → 法律信息 → 移植的代码」（`LegalInfoView.swift` 的 `chromiumNotice`）。只搬了算进度的部分 |
| Firefox iOS、Brave 的代码 | MPL-2.0 | 可以（前提是不带 Exhibit B 的「与次级许可证不兼容」声明；原文件保持 MPL-2.0） |
| DuckDuckGo、swift-markdown、OpenSSL 3 | Apache-2.0 | 可以 |
| STTextView | GPLv3 或商业 | **仅商业授权可以**；GPLv3 版不在 `APP_STORE.md` 豁免内，不可直接上 App Store |
| 其他第三方 LGPL（LGPLv2.1 / LGPLv3） | LGPL | **不引入**（iOS 静态链接与 App Store 签名/DRM 环境下难以满足用户替换重链接及 LGPLv3 反 DRM 要求，且不在 `APP_STORE.md` 豁免内）；xdiff 是唯一的例外，见上 |
| 仅 GPLv2 的代码（git 本体、BusyBox） | GPLv2-only | **不可以** |

**双许可的依赖**选其中一项并写在这里：DOMPurify 选 Apache-2.0。

## 为什么不带 ELK

（2026-12-08 定）Mermaid 12 把 ELK 当作可选的排版引擎一起打包，许可证是 `EPL-2.0 OR GPL-3.0-or-later`，审计前没有记录。
按 GPL 那一项用，就是把别人的 GPL 代码放上 App Store，正是本项目另向贡献者要授权才避开的冲突；按 EPL-2.0 用，第 3.2(b) 条要求分发所用的协议
代表 ELK 的全体贡献者排除担保和责任，苹果的标准最终用户许可协议只替开发者免责（推断）。所以不带：预览页从 Mermaid 的 ESM 入口自己打包，
打包时删掉 ELK 排版器的注册（`Web/Preview/build.mjs` 的 `noElk`；Mermaid 改了写法，构建就失败）。图里写了 `layout: elk`、
`flowchart-elk` 时，Mermaid 回退到默认的 dagre，照样出图，只是排版不同（`test/verify.mjs` 第 6 节）。`mermaid.min.js` 由 5.6 MB 降到 3.9 MB
（gzip 1.6 MB → 1.1 MB）。GitHub 网页支不支持 ELK 排版，没查到官方说法（未验证）。

## 依赖记录

**2026-12-09 依赖：Playwright（Apache-2.0，只用于测试）。** `Web/Preview/test/verify.mjs`使用Playwright的WebKit测预览页。`playwright`列在`devDependencies`里，锁文件固定为1.66.0。它不随App分发，第三方声明里不列。

**2026-12-13 依赖：MathJax 3.2.2 → 4.1.3，字体 NewCM。** 做法见 ADR-003。两个字体包的 npm 元数据写 Apache-2.0，但包里没带许可证全文；
`package.json` 指向的 `mathjax/MathJax-fonts` 仓库公开访问不到，全文取自 MathJax 4.1.3 主仓库的 `LICENSE`（与 `mathjax` 包自带的逐字节相同），
放在 `scripts/third-party-licenses/@mathjax/`。

## MathJax 字形的许可证

（2026-12-13 定：GFL 只对字体放行，补上声明）npm 元数据的 Apache-2.0 只管 JavaScript 代码，不管字体本身。
出处是 [mathjax/MathJax#1856](https://github.com/mathjax/MathJax/issues/1856)：2017 年有人问 MathJax 字体的许可证，团队回复应按 SIL OFL 授权，
文件一直没改；2026-12-09 首席开发者 dpvc 在同一个 issue 里说明：
- Apache-2.0 只适用于 JavaScript。
- v3 的字体沿袭 v2 的 MathJax TeX 字体，由开源的 Computer Modern 经 mftrace 描出（具体许可证他没点名；2017 年的回复说应为 OFL，
  提问者说 v3 的 WOFF 文件里写着 OFL，我们没核对）。
- v4 默认字体基于 New Computer Modern，许可证是 GUST 字体许可证（GFL，与 LPPL 1.3c 等同）；少数字符取自 AMS 的 msam10（OFL）。
  CTAN 上 New Computer Modern 登记为 GFL 或「GPL-3 加字体例外」二选一，后者与 ELK 同理不能用。

issue 在 2026-12-11 关闭后又被重新打开，包里至今没有字体许可证的正式说明。同日早些时候作者定先不管，照 npm 元数据把两个字体包记成 Apache-2.0；
当晚改定：把 GFL 加进 `AGENTS.md` 第 5 条，只对字体放行，补上声明。依据：
- 字体是和程序分开的作品，GFL 管字形本身，不牵动 App 代码的许可证；LPPL 1.3c 没有禁止附加条款的条款，和 App Store 的条款不冲突（推断，没请律师看）。
- 分发 MathJax 转换的字形，按 LPPL 第 2 条算分发修改版。第 6 条要求修改版说明自己是修改版、写明改了什么、不暗示原作者提供支持、
  附原版或取得原版的办法，这些写在声明的 NOTICE 里。GFL 另请求（不强制）修改版改名，MathJax 已改名为 mjx-ncm。

做法（`scripts/third-party-notices.mjs` 的 `FONTS`、`GLYPHS_IN`，文本在 `scripts/third-party-licenses/fonts/`）：
- New Computer Modern 记成一个组件，许可证写 `LPPL-1.3c`（SPDX 没有 GFL 的标识）。所在文件是 `tex-svg.js`（基础字形直接打在主脚本里，
  抽查 154 个字形路径都在 NewCM 的字形文件里，不带字体的 `tex-svg-nofont.js` 里一个也没有）、NewCM 的 40 个 `svg/dynamic/*.js` 和 mhchem 的 `svg.js`。
  附 NOTICE（包里 woff2 字体 name 表的版权声明原文、修改说明、原版出处）、GFL 和 LPPL 1.3c 全文。
- AMS msam10 记成一个 OFL-1.1 组件，附 NOTICE 和 OFL 全文。具体是哪些字形、原字体完整的版权声明还没核对，所在文件先按整套 NewCM 字形列。
- mhchem 字形扩展：包里 woff2 字体的版权声明和 NewCM 的一字不差（Antonis Tsolomitis，GFL），记在 New Computer Modern 名下。
- 全文来源：GFL 取自 npm 包 `mathjax@2.7.9`（去掉每行开头的「% 」），OFL 取自同一个包，LPPL 1.3c 取自 `spdx-license-list@6.12.0`。
  CTAN、tug.org 在云端环境里打不开，以后有机会和原文对一下。
- 字形和 mathjax、`@mathjax/` 各包的版本挂钩：升级后没改 `GLYPHS_IN`，构建失败，先核对新版本的字形来源再放行。

这次在云端改的：当时没跑 `npm ci` 和 `node build.mjs`，预览页的两份声明是用已提交的清单搭假的 `node_modules`
重新生成的。2026-12-13 已在 Mac 上实跑 `node build.mjs`（含之后单列的 `mhchemparser`，共 82 个组件）、`node test/verify.mjs`
与 `Packages/MarkdownCore` 的 `swift test`（173 项），生成结果与提交里的声明逐字节一致，测试全部通过。
