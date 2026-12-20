# ADR-009 许可证：GPL-3.0-only（已定）

[返回技术决策目录](../decisions.md)

**含义。** 明确限定为 GNU GPL 仅第 3 版（`GPL-3.0-only`，按 GPLv3 第 14 条，不含「或任何更新版本」），
并附 `libgit2` 链接例外（`LINKING-EXCEPTION.md`）。任何人可以拿到源码、修改、再分发，但衍生作品也必须以 GPLv3 开源。可以收费。

本节说的「审计」指 2026-12-08 的法律与许可审计（`docs/audit-legal-v0.1.3.md`）。2026-12-10 把只记在它里面的事挪进本节的「合规待办」和
「请律师看的问题」之后，那份审计删掉了，原文用 `git log -- docs/audit-legal-v0.1.3.md` 找。

**依赖是否兼容（同时满足 GPL-3.0-only 与 App Store 上架）。**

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

**为什么不带 ELK**（2026-12-08 定）。Mermaid 12 把 ELK 当作可选的排版引擎一起打包，许可证是 `EPL-2.0 OR GPL-3.0-or-later`，审计前没有记录。
按 GPL 那一项用，就是把别人的 GPL 代码放上 App Store，正是本项目另向贡献者要授权才避开的冲突；按 EPL-2.0 用，第 3.2(b) 条要求分发所用的协议
代表 ELK 的全体贡献者排除担保和责任，苹果的标准最终用户许可协议只替开发者免责（推断）。所以不带：预览页从 Mermaid 的 ESM 入口自己打包，
打包时删掉 ELK 排版器的注册（`Web/Preview/build.mjs` 的 `noElk`；Mermaid 改了写法，构建就失败）。图里写了 `layout: elk`、
`flowchart-elk` 时，Mermaid 回退到默认的 dagre，照样出图，只是排版不同（`test/verify.mjs` 第 6 节）。`mermaid.min.js` 由 5.6 MB 降到 3.9 MB
（gzip 1.6 MB → 1.1 MB）。GitHub 网页支不支持 ELK 排版，没查到官方说法（未验证）。

**双许可的依赖**选其中一项并写在这里：DOMPurify 选 Apache-2.0。

**第三方声明**（2026-12-09）。两个 JS 构建都按 esbuild 的 metafile 列出真正打进产物的 npm 包，收集包里自带的许可证全文，生成供人阅读的声明。
包目录按解析软链接后的真实路径归并，保留同一个包在各个产物里的用途。写入前核对组件标识唯一、许可证和声明格式。
预览页写入`Web/Preview/THIRD-PARTY-NOTICES.md`，语言服务写入自身的`dist/THIRD-PARTY-NOTICES.md`。
App的「设置 → 关于 → 法律信息」读取随包分发的`Web/Preview/dist/third-party-notices.json`。打进来的包许可证不在白名单里、
或者包里找不到全文，构建失败（`scripts/third-party-notices.mjs`）。整文件复制的（MathJax、GitHub 样式、highlight.js 的配色）在构建脚本里手工列；
MathJax 文件里的字形另按原字体的许可证列成组件（`FONTS`、`GLYPHS_IN`，见下面「MathJax 字形的许可证」）；
MathJax 预先打进自己文件里的别的 npm 包也单独列（`EMBEDDED`、`EMBEDDED_IN`）：`mathjax@4.1.3` 的 `input/tex/extensions/mhchem.js` 里嵌着
mhchemparser 4.2.1（Martin Hensel，Apache-2.0；文件中段保留着它的文件头，写着版本和版权），2026-12-13 补上，许可证全文取自 npm 包，
放在 `scripts/third-party-licenses/mhchemparser@4.2.1/`。复制的 MathJax 文件里，除了 MathJax 自己，只有这一处别人的版权注释（同日逐个文件查过）。
产物末尾保留各包自带的许可注释（`legalComments: 'eof'`）。这个生成器只管 npm 包，阶段 2 接入 libgit2 时，它和 xdiff 等组件的声明要另外加进来。

**2026-12-16 补（修复重构计划 2C）**：

- **MPL-2.0 的 Exhibit B 判定改准。** 标准 MPL-2.0 全文自带 Exhibit B 的模板（末尾的标题和那句声明），1.5、3.3、10.4 节也提到
  「Incompatible With Secondary Licenses」。原先按这两个词拦，凡是附了标准全文的包都会被拦下；当时附全文的只有 DOMPurify，它选的是 Apache-2.0，没走到这一步。
  现在只拦两种：SPDX 标识写成 `MPL-2.0-no-copyleft-exception` 的；许可证文本里真的附了那句声明的（去掉正文末尾的一处模板再找，折行、缩进、弯引号、
  源文件注释的前缀都认）。只看许可证文件证明不了源文件头里没附声明，所以选用 MPL-2.0 的包还要人工确认，按版本列进 `APPROVED_MPL_NO_EXHIBIT_B`，
  没列的构建失败；目前没有选用 MPL-2.0 的包。嵌在别的包里的组件（`EMBEDDED`）也做同样的检查，原先漏了。
- **OFL-1.1 只对字体放行。** `AGENTS.md` 第 5 条本来这么写，脚本的通用白名单和 `LegalNoticesTests` 却把它和 MIT 等放在一起：npm 包声明成 OFL-1.1 也能过。
  现在它和 `LPPL-1.3c` 一样只用于 `FONTS` 里的字形，npm 包声明成这两种都构建失败。
- **组件排序固定用英文的排序规则。** 不带参数的 `localeCompare` 跟着 `LC_ALL`、`LANG` 走（丹麦语把 `aa` 排在 `z` 后面），换个环境重新生成会和已提交的对不上。
  两个构建按新规则重新生成，已提交的声明一字未变，`LC_ALL=da_DK.UTF-8` 下也一样。
- **离线校验 `node scripts/third-party-notices.mjs --check`（Q2、Q8）。** 不用 `node_modules` 和 esbuild；不写文件时校验已提交的预览页 Markdown 与 JSON、
  语言服务 Markdown，也可以指定文件（JSON 跟在对应的 Markdown 后面）。查格式（拆开再按生成规则排一遍，要一字不差，所以手改过就报）、
  许可证白名单（字体项按 `FONTS` 核对）、许可证全文不为空、Markdown 与 JSON 一致；有问题退出码 1。漏了依赖、和产物对不上，要重新构建才查得出来，
  预览页用`node Web/Preview/build.mjs --check`核对。只有直接运行声明脚本才执行离线校验，被构建脚本 import 时不执行；按真实路径比，从软链接运行也认。
  测试在 `scripts/third-party-notices.test.mjs`，标准 MPL-2.0 全文的样本在 `scripts/fixtures/MPL-2.0.txt`（原样取自 npm 包 dompurify@3.5.1 的 `LICENSE-MPL`）。

**App Store。** FSF 认为 App Store 的条款与 GPL 冲突。对你自己写的代码没有影响：你是版权人，
可以用任何方式发行。有影响的是**别人以 GPL 贡献进来的代码**。两种常见做法：

1. 仿照 iSH 的 `LICENSE.IOS` 和 Mosh 的 `COPYING.iOS`，对所有人承诺不因 App Store 条款与 GPL 的冲突追究。
2. 保持对外为纯 GPLv3，由贡献者向项目维护者授予永久、不可撤销、免版税的 App Store 分发及书面转授权（轻量不对称 CLA）。

本项目采用第 2 种做法。没有沿用 iSH 的 `LICENSE.IOS` 文件名，改叫 `APP_STORE.md`，避免熟悉 iSH 的开发者或开源合规扫描器把它误认成「对所有人的对外例外」。

**外部贡献**（已定，2026-12-08）：接受。因为本项目是对外纯 GPLv3、对内额外收取 App Store 分发权的**不对称授权**，
GitHub 服务条款默认的 `inbound = outbound` 无法覆盖这项额外授权，所以贡献者要明确同意 `CONTRIBUTING.md` 里的贡献者条款。
2026-12-08 按审计把条款合并成唯一的一份第 1.1 版（以英文为准，附中文说明；`APP_STORE.md` 和 PR 模板只引用版本号）：

- 定义「维护者」（持有 GitHub 账号 `Mr-Drinking`、用户 ID 176790195 的人，该人控制或书面指定的官方 App 发行主体，以及继受人和受让人）
  和「Apple 分发渠道」（App Store、TestFlight、自定 App、其他应用商城、网页分发等由 Apple 运营、授权或要求的渠道）；
- 第 1 条：贡献按 `GPL-3.0-only` 发布，连同 `LINKING-EXCEPTION.md` 的附加许可和 `TRADEMARKS.md` 的附加条款；
- 第 2 条：另向维护者授予永久、不可撤销、全球、非排他、免版税的著作权许可及必要专利许可，可经 Apple 分发渠道免费或收费分发
  含该贡献的 MDMdE 或基于它的 App，不受渠道条款与 GPL 冲突的影响，并可书面转授给第三方；
- 第 3 条（2026-12-08 定，保留）：授权维护者代为给 MDMdE 整体（含该贡献）加 GPLv3 第 7 条的附加许可。以后要对所有人放开 App Store、
  或调整链接例外，不必回头找每位贡献者；贡献本身始终可按 `GPL-3.0-only` 使用；
- 第 4 条：第三方材料要在 PR 里标明来源和许可证，许可证须在白名单内，第 2、3 条只涉及贡献者自己持有的权利；
- 第 5 条：贡献者确认有权作出这些授权（含雇主、客户的权利）；第 6 条：不提供担保；第 7 条：版本，贡献按提交时同意的版本。

著作人身权（审计附录 A 的可选条款）没有放进 1.1 版，留给律师定（2026-12-08）；候选文本见下面的「请律师看的问题」。第 1.0 版没有外部贡献者签过，直接换成 1.1 版。

确认方式：PR 模板里勾选；PR 以外的补丁在提交说明里写「I agree to the MDMdE Contributor Terms version 1.1」。
**收第一份外部 PR 之前启用签署机器人**（2026-12-08 定）。2026-12-13 采用仓库内的 GitHub Actions 工作流
（`.github/workflows/cla.yml`、`scripts/cla.mjs`），原候选 [CLA Assistant Lite](https://github.com/contributor-assistant/github-action)
已归档。工作流只执行主仓库 `main` 的脚本，按完整提交 SHA 固定 `actions/checkout`，运行时只用 Node.js 内置模块和 GitHub API。

- 每个提交及其共同作者按 GitHub 返回的数字 ID 去重，连同 PR 发起人逐人检查，只有维护者 ID 176790195 豁免。
  账号无法关联、单个提交的作者清单不完整或读取失败时不放行。维护者应核查提交归属，尤其是 AI 代理署名和第三方材料。
- 只认新建的 PR 对话评论。签名写入独立分支 `cla-signatures` 的 `v<版本>/<数字 ID>.json`，同版复用。
  每版留存英文快照 `v<版本>/TERMS.md`。摘要从英文标题到中文说明前的引文末尾，末尾只保留一个 LF。
- `main` 的必需提交状态为 `MDMdE CLA`，写在 PR 最新提交上。存档分支要求 `MDMdE CLA archive`，禁止普通用户删除和强推。
  两项检查均指定来源 GitHub Actions（App ID 15368），管理员可绕过。日常直接推送不经过 PR 签署检查。
- 条款升版时同步更新 `CONTRIBUTING.md`、PR 模板、其他版本引用及脚本里的版本号和摘要，运行 `node --test scripts/cla.test.mjs`。
  更改进入 `main` 后，工作流会保存新快照并重查所有打开的 PR。可在 Actions 的 MDMdE Contributor Terms 中手动重跑；
  单个 PR 可评论 `cla recheck`。重查只读取既有签名，存档失败需重跑原签署事件或新发评论。

**App Store 上架只许官方 App**（已定，2026-12-08）。起草时先照 Mosh 的 `COPYING.iOS`、iSH 的 `LICENSE.IOS` 写成对所有人的承诺
（只要其他方面遵守 GPL，就不因它与 App Store 条款冲突追究），作者看过后没有采用，那一稿没有公开过。改成只给官方 App 的理由：

- 放开容易收回难：对所有人的承诺一旦公开、被人依赖，又按它收了贡献，就很难收回；先只给官方 App，以后想放开随时能补一条声明。
- 作者靠 App Store 收费：放开之后，别人只要公开源码就能改名上架，名称和商标拦不住改了名的版本。
- 不放开就保留了投诉的办法：按自由软件基金会的看法，把 GPL 代码放上 App Store 本身就与 GPL 冲突。2010 年当时以 GPLv2 发布的 VLC
  有一位核心作者以此向苹果发起版权投诉，另一家公司移植的 VLC iOS 版在 2011 年 1 月被下架
  （[9to5Mac 的报道](https://9to5mac.com/2011/01/07/vlc-for-ios-removed-from-the-app-store/)）。这靠的是苹果处理版权投诉的做法，没有上过法庭。

代价：不对等，贡献者的代码官方 App 能上架，他们自己的分支却不能，可能劝退一些人；对用户有益的分支也要作者点头才能上架。
别人想上架分支，先开 issue 来问，作者个案书面许可（`APP_STORE.md` 的转授权已覆盖「基于 MDMdE 的 App」，可合法向改名改图标的第三方分支出具书面许可）。

**名称、图标与其他品牌素材**（已定，2026-12-08）：不随 GPL 授权，见 `TRADEMARKS.md`。

- 按 GPLv3 第 7(d)、7(e) 条的允许，不授予「MDMdE」「Mr. Drinking's Markdown Editor」「斟酌」「斟酌・Markdown 写作编辑器」及作者名「Mr. Drinking」的商标权利，也不得未经许可将作者名用于宣传背书；
- App 图标及其他官方品牌素材（徽标、字标等）保留一切著作权，不随 GPL 授权；
- 修改版按第 7(c) 条必须以合理方式标明与原版不同：不用这些名称和官方图标，不暗示官方；所有构建（改没改都一样）按第 7(e) 条不授予商标许可，
  用这些名称或官方图标、品牌素材对外分发须事先书面许可。后一条是商标政策，不是 GPL 的附加条件，不限制复制、修改、分发代码的权利
  （2026-12-08 按审计改：原来把「未修改也要换名」写成了许可条件，超出第 7 条允许的范围，接收者可以把它当作进一步限制删掉）；
- **与 GPL 对应源码的协调**：公开仓库默认不附带图标（2026-12-13 定，不再制作开源占位图标），确保 GPL 源码可按第 4/6 条自由复制、编译与再分发；官方专有图标与品牌素材和默认构建隔离（如仓库里放有官方素材，仅限个人克隆与本地测试，不得带官方素材对外分发成品）；
- **中国大陆商标现实**：中国采用商标申请在先原则，「斟酌」属常用词，在未就第 9 类核准注册前，商标声明在大陆的维权力度有限（原创图标则自创作完成起享有著作权，必要时可做作品登记）。

**提交署名与 AI 写的代码**（2026-12-08）。作者本人的提交统一署名 Mr. Drinking（2026-12-08 统一了作者名；2026-12-13 公开仓库前将作者提交邮箱统一为公开邮箱 `shenzehou@gmail.com`）；
AI 编码代理写的提交保留它自己的署名（Claude），并带 `Co-Authored-By`，如实反映开发方式。完全由 AI 生成的内容能否受著作权保护，
各国结论不一（审计第 8 条）：美国版权局 2025-01-29 的报告（Copyright and Artificial Intelligence, Part 2: Copyrightability）认为
完全由 AI 生成的内容不受保护，只给提示词一般不够，人对 AI 产出的选择、编排、修改可以受保护；北京互联网法院 2023 年 11 月的李某诉刘某案
认定体现了人的智力投入（提示词、参数、反复调整和筛选）的 AI 生成图片构成作品，之后的案件要求拿出生成过程的记录作证据。
GPL、「只许官方 App 上架」和版权投诉都以著作权为前提，所以保留人的创作证据（ADR、设计文档、审阅记录、改动说明；会话记录方便的话按版本存档），
商标也更要紧（见下面的待办）。发版权投诉时，主张人写的部分（设计、文档、界面文字、对代码的选择与编排、人工修改）以及整体作为汇编作品的权利；
「© 2026 Mr. Drinking」照写，但不要把它当作证明（推断）。审阅时留意 AI 有没有原样吐出别处的代码，尤其是 GPL 代码。

阶段 1 与上架前的合规待办（2026-12-10 更新状态）：

- 已完成（2026-12-08、09）：
  - 源文件头加注 `SPDX-License-Identifier: GPL-3.0-only` 及指向 `LINKING-EXCEPTION.md` 和 `TRADEMARKS.md` 的声明（正式工程、`Packages/`、预览页源码）；
    预览页和语言服务的`package.json` 改为 `GPL-3.0-only` 并加 `"private": true`。
  - 构建时生成第三方声明，去掉 ELK（见上）。
  - App 里的「设置 → 关于 → 法律信息」：版权、GPL 声明与不提供担保、GPL 全文、两份附加条款、源代码地址、第三方组件及其许可证全文
    （GPLv3 第 5(d) 条）。`testLegalInformationPage`已在iOS 27.3的iPhone模拟器通过，真机和人工验收未验证。
  - 隐私清单（`App/Resources/PrivacyInfo.xcprivacy`：UserDefaults 原因 `CA92.1`，文件时间戳原因 `C617.1`、`3B52.1`、`DDA9.1`，不追踪、不收集）
    和出口合规键 `ITSAppUsesNonExemptEncryption: false`。阶段 2 接入 libgit2 的 HTTPS、SSH 和 CryptoKit 签名后重新判断出口合规；
    首发上欧盟区，法国对加密产品另有申报要求，到时一起看（未核实）。苹果文档还提醒，用豁免加密的可能要向美国政府交年度自我分类报告，
    适不适用也到时确认（未验证）。2026-12-10 按 v0.1.9 的代码重扫，要声明原因的接口仍只有 UserDefaults 和文件时间戳，隐私清单不用改。
- 上架前要做：
  - 仓库公开；每次上传 App Store Connect 都打标签（如 `v0.1.3-4`），标签里要有构建脚本、`project.yml`、锁文件、前端源码、`dist/`和`Web/Preview/THIRD-PARTY-NOTICES.md`
    （GPLv3 第 6(d) 条）。法律信息页的源码链接现在指向仓库首页，打标签后可以改成指向对应版本。阶段 2 起把 libgit2 源码包的 SHA-256 写进构建脚本，
    源码包挂在对应的 GitHub Release 上。
  - 公开仓库不附带图标，官方图标与品牌素材放在独立路径并在发布构建时注入（审计建议集中到 `Config/Branding.xcconfig` 加一张字符串表）。
    2026-12-10 查：`AppIcon.appiconset` 里没有图标；「斟酌」写死在 `project.yml`、`InfoPlist.strings` 和 10 个 Swift 文件里。
    2026-12-11 起正式图标用 Icon Composer 做，放在不入库的 `Config/Branding/`。2026-12-12（作者定）：图标内容缩到 97%（图层的 `position.scale`；先试过 93%，当天改回比原来小 3%）；
    默认图标 `AppIcon.icon` 一直是黑色，样子与原来深色外观下的一样；原来跟随深浅外观切换的那套改名 `AppIcon-Adaptive.icon`，作为备选图标
    在设置 › 外观里切换。同日（作者定）去掉这个开关，不再打备选图标；随后默认改回白色：跟随深浅外观的那套改回 `AppIcon.icon`（浅色主屏白底黑字，深色主屏黑底白字），一直黑色的那套已删除。图标带玻璃、中性阴影（50%）和半透明（30%）三项特效，两个图层相同。2026-12-13（作者定）：公开仓库不配置开源占位图标，保持 `AppIcon.appiconset` 为空即可，正式图标继续放在不入库的 `Config/Branding/`。
  - 商标：在国家知识产权局的商标网查「斟酌」「MDMdE」在第 9 类（软件）、第 42 类有没有在先注册，能注册就申请；「斟酌」是常用词，
    能否核准问代理机构。2026-12-13 作者已检索，几个待选商标目前均未被注册。图标定稿后做作品登记；可以考虑计算机软件著作权登记，申请时如实说明开发方式。
  - 隐私政策网址：文稿只在本机和用户选的位置；预览遇到文档里的网络图片、音视频会直接连那些服务器；阶段 2 起 Git 只连用户配置的远端。
    App Store Connect 的隐私标签填「不收集数据」。中国大陆对 App 内展示隐私政策的方式另有要求，未核实。
  - 中国大陆区：ICP 备案（见 `docs/roadmap.md`）；生成式 AI 申报「否」（首发没有生成式 AI 功能）。阶段 2 做提交说明生成（Foundation Models）之前，
    重查它在国行设备上能不能用、怎么申报：苹果中国官网说 iOS 27.3 起陆续开放 Apple 智能（`docs/research/apple_platform.md`）。按 App Store Connect 的说明，
    功能在那里没有或关掉时可以申报「否」，所以在中国大陆区关掉这个功能风险最低（审计第 7 条）。
  - 欧盟区（2026-12-09 定首发就上）：在 App Store Connect 申报经营者身份，地址、电话、邮箱会公开显示在欧盟区的产品页上，作者接受公开
    （见 `docs/roadmap.md`）。
  - 商店文案、截图、关键词里不出现 Safari 及其图标，也不放别家 App 的名字（审核指南 5.2.5、2.3.7）。
  - 首份外部 PR 合并前核实每位贡献者的签署记录和第三方材料声明（见上）。
- 以上都不是法律意见，也没有经懂开源许可的律师审阅。正式收费上架及合并外部 PR 之前，请专业律师看下面这些问题。

**请律师看的问题**（2026-12-10 从审计里挪过来）：

1. 最终文本：贡献者条款 1.1 版、`APP_STORE.md`、`TRADEMARKS.md`、`LINKING-EXCEPTION.md`。
2. 本节按条文推出来的几条结论：别人的 GPL 代码不能随官方 App 上架；xdiff（LGPL-2.1+）按第 6(a) 条为每个版本公开完整对应源码就够；
   「所有构建都不授予商标许可」是商标政策，不算 GPL 的进一步限制。
3. 著作人身权：要不要写进贡献者条款。中国著作权法里的署名权、修改权、保护作品完整权不能转让，官方 App 会改动贡献者的代码。
   审计起草的候选文本（未经律师审阅）：

   ```
   Moral rights. To the extent permitted by applicable law, you agree not to
   assert moral rights in your contribution against the Maintainer's exercise
   of the rights granted in section 2. Attribution is kept in the project's
   version history.
   ```

4. 准据法和争议解决：贡献者条款都没写。
5. 署名（可选，作者没定）：要不要按 GPLv3 第 7(b) 条再加一条附加条款，要求分支保留「基于 MDMdE（Mr. Drinking）」这样的署名。
   法律信息页显示了第 5(d) 条的适当法律声明，有交互界面的分支也得照样显示版权声明和许可说明；7(b) 管的是在此之外的署名（推断）。

**提醒。** 开源后别人可以拿源码自己构建、修改、分发，GPL 保证他们也得开源。App Store 上只许官方 App（见上）；在 App Store 以外的渠道，
GPL 不阻止他们发布，名称与品牌素材（`TRADEMARKS.md`）是主要的保护。

**2026-12-09 依赖：Playwright（Apache-2.0，只用于测试）。** `Web/Preview/test/verify.mjs`使用 Playwright 的 WebKit 测预览页（v0.1.3 代码审计第十节第 2 部分），
`package.json` 的 `devDependencies` 加了 `playwright`。它不进 App 包，也不进 `dist/`，第三方声明里不列。2026-12-11 补锁文件，锁定 Playwright 1.66.0。验证命令为 `npm ci`、`npx playwright install webkit`、`node build.mjs` 和 `node test/verify.mjs`。重新生成的预览第三方声明与提交中的文件一致。MathJax 的 `ui/safe` 扩展随 MathJax（Apache-2.0）一起复制进 `dist/vendor/mathjax-safe.js`（2026-12-13 升到 v4 后在 `dist/vendor/mathjax/ui/safe.js`）。

**2026-12-13 依赖：MathJax 3.2.2 → 4.1.3，字体 NewCM。** 做法见 ADR-003。两个字体包的 npm 元数据写 Apache-2.0，但包里没带许可证全文；
`package.json` 指向的 `mathjax/MathJax-fonts` 仓库公开访问不到，全文取自 MathJax 4.1.3 主仓库的 `LICENSE`（与 `mathjax` 包自带的逐字节相同），
放在 `scripts/third-party-licenses/@mathjax/`。

**MathJax 字形的许可证（2026-12-13 定：GFL 只对字体放行，补上声明）。** npm 元数据的 Apache-2.0 只管 JavaScript 代码，不管字体本身。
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
