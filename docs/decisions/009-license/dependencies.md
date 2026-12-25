# ADR-009 · 依赖与许可证

[返回ADR-009](README.md)

## 依赖是否兼容

依赖要同时满足`GPL-3.0-only`和App Store上架。许可证白名单（SPDX标识）只在`AGENTS.md`规则5维护，`scripts/third-party-notices.mjs`和`LegalNoticesTests`里的清单照它写。

引入或升级依赖就改下面这张表，双许可的写明选了哪项。

| 依赖 | 许可证 | 能否并入 |
| --- | --- | --- |
| libgit2 | GPLv2-only加链接例外 | 可以，**须配合`LINKING-EXCEPTION.md`**（libgit2自身的链接例外避免它传染宿主，但GPLv3第5(c)/6条反过来要求对应源码整体按GPLv3授权，因此MDMdE一侧须按GPLv3第7条加链接例外；例外照自由软件基金会的范本写，也覆盖该库的修改版） |
| libgit2内含的xdiff | `LGPL-2.1-or-later`（其中`xhistogram.c`是BSD-3-Clause，据Debian的逐文件清单） | 可以，**唯一的LGPL例外**。LGPL-2.1第3条允许改按GPL使用；第6条的重新链接按6(a)满足：每个版本公开完整对应源码（含所用libgit2的源码和构建脚本）。不改xdiff，要改就公开改动；第三方声明里放LGPL-2.1全文。阶段2接入时按libgit2 1.9.7源码包的许可说明和`deps/`逐个核对 |
| 预览页（`Web/Preview/dist`）：markdown-it及插件、highlight.js、github-markdown-css、Mermaid及其依赖（d3、cytoscape、dagre-d3-es、KaTeX、lodash-es、marked、roughjs、dayjs、chevrotain等） | MIT、ISC、BSD-2-Clause、BSD-3-Clause、Apache-2.0 | 可以。逐个列在`Web/Preview/THIRD-PARTY-NOTICES.md` |
| Eclipse ELK（`elkjs`，Mermaid的可选排版引擎） | EPL-2.0 OR GPL-3.0-or-later | **不打进App**（已定），见[为什么不带ELK](#为什么不带elk) |
| MathJax（`mathjax@4.1.3`、`@mathjax/mathjax-newcm-font@4.1.3`、`@mathjax/mathjax-mhchem-font-extension@4.1.3`） | 代码Apache-2.0；字形是New Computer Modern（GFL，即LPPL 1.3c），其中部分符号取自AMS msam10（OFL-1.1） | 可以。GFL只对字体放行，字形单独列进第三方声明，见[MathJax字形的许可证](#mathjax字形的许可证)。mhchem扩展里嵌着的mhchemparser（Apache-2.0）也单独列 |
| DOMPurify | MPL-2.0或Apache-2.0 | 可以，选Apache-2.0，避免MPL文件级copyleft义务 |
| 语言服务（`spikes/03-language-service/dist/mdls.js`，还没接进App）：vscode-markdown-languageservice、vscode-languageserver系列、markdown-it、node-html-parser、css-select等 | MIT、BSD-2-Clause、ISC | 可以。逐个列在`spikes/03-language-service/dist/THIRD-PARTY-NOTICES.md` |
| Playwright | Apache-2.0 | 可以，只用于测试：`Web/Preview/test/verify.mjs`用它的WebKit测预览页。列在`devDependencies`里，不随App分发，第三方声明里不列 |
| FSNotes、Runestone、SwiftTerm、妙言（MiaoYan） | MIT | 可以。只参考做法，没有搬代码（抽查过，没有逐一比对） |
| Chromium iOS的全屏模型（`ios/chrome/browser/fullscreen/`，2026-12-10主干） | BSD-3-Clause | 可以。移植成Swift，在`MarkdownCore.ScrollChromeModel`；取自哪几个文件、没搬什么写在源文件头，那里也保留着Chromium的版权声明和许可证全文。以二进制分发时的声明放在App的「设置 › 关于斟酌 › 法律信息 › 移植的代码」（`LegalInfoView.swift`的`chromiumNotice`） |
| VS Code内置的Markdown编辑器（npm包`@vscode/markdown-editor@0.0.2-205`的`src/commands/editCommands.ts`） | MIT | 可以。列表、引用里的回车、退格、Tab规则移植成Swift，在`MarkdownCore.ListEditing`；取自哪几个函数、哪里有意不一样写在源文件头，那里也保留着微软的版权声明和许可证全文。App里的声明同上（`LegalInfoView.swift`的`vscodeNotice`）。包里没带许可证全文，取自VS Code 1.151.1的`ThirdPartyNotices.txt` |
| VS Code 1.151.1的`src/vs/base/common/filters.ts`（`fuzzyScore`、`fuzzyScoreGracefulAggressive`） | MIT | 可以。写链接时筛候选的打分移植成Swift，在`MarkdownCore.FuzzyMatch`；源文件头写着移植了什么，保留着微软的版权声明和许可证全文。对照数据用它的源码跑出来（`scripts/gen-fuzzy-fixtures.mjs`）。App里的声明同上（`LegalInfoView.swift`的`vscodeMatchingNotice`） |
| markdown-it 15.0.3的块级解析（`rules_block`、`parser_block`和它们用到的几个辅助函数），markdown-it-footnote 4.0.0的`footnote_def` | MIT | 可以。逐条移植成Swift，在`MarkdownCore.BlockParser`；取自哪些文件、哪里有意不一样写在源文件头，那里也保留着版权声明和许可证全文。App里的声明同上（`LegalInfoView.swift`的`markdownItNotice`），取自npm包里的`LICENSE`。预览页里打包的那一份另在`Web/Preview/THIRD-PARTY-NOTICES.md` |
| Firefox iOS、Brave的代码 | MPL-2.0 | 可以（前提是不带Exhibit B的「与次级许可证不兼容」声明；原文件保持MPL-2.0） |
| DuckDuckGo、swift-markdown、OpenSSL 3 | Apache-2.0 | 可以 |
| STTextView | GPLv3或商业 | **仅商业授权可以**；GPLv3版不在`APP_STORE.md`豁免内，不可直接上App Store |
| 其他第三方LGPL（LGPLv2.1 / LGPLv3） | LGPL | **不引入**（iOS静态链接与App Store签名/DRM环境下难以满足用户替换重链接及LGPLv3反DRM要求，且不在`APP_STORE.md`豁免内）；xdiff是唯一的例外，见上 |
| 仅GPLv2的代码（git本体、BusyBox） | GPLv2-only | **不可以** |

## 为什么不带ELK

Mermaid 12把ELK当作可选的排版引擎一起打包，许可证是`EPL-2.0 OR GPL-3.0-or-later`，选哪一项都不合适：

- 按GPL那一项用，就是把别人的GPL代码放上App Store，正是本项目另向贡献者要授权才避开的冲突。
- 按EPL-2.0用，第3.2(b)条要求分发所用的协议代表ELK的全体贡献者排除担保和责任，苹果的标准最终用户许可协议只替开发者免责（推断）。

所以预览页从Mermaid的ESM入口自己打包，打包时删掉ELK排版器的注册（`Web/Preview/build.mjs`的`noElk`；Mermaid改了写法，构建就失败）。图里写了`layout: elk`、`flowchart-elk`时，Mermaid回退到默认的dagre，照样出图，只是排版不同（`test/verify.mjs`第6节）。GitHub网页支不支持ELK排版，没查到官方说法（未验证）。

## MathJax字形的许可证

已定：GFL只对字体放行，字形按原字体的许可证单独列进声明。

npm元数据的Apache-2.0只管JavaScript代码，不管字体本身。包里没有字体许可证的正式说明，出处是首席开发者dpvc 2026-12-09在[mathjax/MathJax#1856](https://github.com/mathjax/MathJax/issues/1856)里的答复（2026-12-22查，issue还开着，没有新说明）：v4默认字体基于New Computer Modern，许可证是GUST字体许可证（GFL，与LPPL 1.3c等同）；少数字符取自AMS的msam10（OFL）。CTAN上New Computer Modern登记为GFL或「GPL-3加字体例外」二选一，后者与ELK同理不能用。

依据：

- 字体是和程序分开的作品，GFL管字形本身，不牵动App代码的许可证；LPPL 1.3c没有禁止附加条款的条款，和App Store的条款不冲突（推断，没请律师看）。
- 分发MathJax转换的字形，按LPPL第2条算分发修改版。第6条要求修改版说明自己是修改版、写明改了什么、不暗示原作者提供支持、附原版或取得原版的办法，这些写在声明的NOTICE里。GFL另请求（不强制）修改版改名，MathJax已改名为mjx-ncm。

声明怎么列（`scripts/third-party-notices.mjs`的`FONTS`、`GLYPHS_IN`，文本在`scripts/third-party-licenses/fonts/`）：

- New Computer Modern记成一个组件，许可证写`LPPL-1.3c`（SPDX没有GFL的标识），附NOTICE（包里woff2字体name表的版权声明原文、修改说明、原版出处）、GFL和LPPL 1.3c全文。所在文件是`tex-svg.js`（基础字形直接打在主脚本里，抽查过）、NewCM的`svg/dynamic/*.js`和mhchem的`svg.js`。mhchem字形扩展里woff2字体的版权声明和NewCM的一字不差（Antonis Tsolomitis，GFL），所以记在同一个组件名下。
- AMS msam10记成一个OFL-1.1组件，附NOTICE和OFL全文。具体是哪些字形、原字体完整的版权声明还没核对，所在文件先按整套NewCM字形列。
- 两个字体包的JavaScript部分按Apache-2.0列。包里没带许可证全文，`package.json`指向的`mathjax/MathJax-fonts`仓库公开访问不到，全文取自MathJax 4.1.3主仓库的`LICENSE`（与`mathjax`包自带的逐字节相同），放在`scripts/third-party-licenses/@mathjax/`。
- 升级MathJax或字体包以后没改`GLYPHS_IN`，构建失败，先核对新版本的字形来源再放行。

**未验证**：GFL、LPPL、OFL的全文取自npm包（来源写在`FONTS`里），没和CTAN、tug.org的原文对过。
