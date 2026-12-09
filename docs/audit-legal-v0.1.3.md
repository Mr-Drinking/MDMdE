# 斟酌 v0.1.3 法律与许可审计

2026-12-08。审计对象：提交 `9d69517`（v0.1.3）。许可、上架、品牌、贡献相关的文件都出自提交 `1be01c2`，下文把它当作 Gemini 改过的那一轮。
只读审计，没有改代码和条款，下一轮照这份清单动手。

这不是法律意见。标「推断」的结论是按许可证原文和公开资料推出来的，没有经过律师。正式收费上架、合并第一份外部 PR 之前，
仍要请懂开源许可的律师看最终文本（ADR-009 已经这样写）。

## 怎么审的

- 逐字读了 `LICENSE`、`LINKING-EXCEPTION.md`、`TRADEMARKS.md`、`APP_STORE.md`、`CONTRIBUTING.md`、PR 模板、`AGENTS.md` 第 5 条、ADR-009 和 README 的许可部分。
- `LICENSE` 与 gnu.org 的 `gpl-3.0.txt` 逐字节比对。
- 打进 App 的东西：`project.yml` 把 `spikes/02-preview-web/dist` 和 `samples` 整目录放进包。查了两个 npm 锁文件里每个依赖的许可证，
  查了构建产物里还剩哪些许可注释。
- libgit2：按构建脚本的编译选项，对照 Debian 为 libgit2 1.9 系列整理的逐文件版权清单。
- 源文件头、`package.json`、Info.plist、图标、App 内的「关于」、用到的需要声明原因的系统接口。
- 上架规定读的是苹果的官方文档（隐私清单的原因代码、出口合规）；欧盟 DSA、个人账号的卖家名、AI 生成内容的著作权，按 2026-12 能查到的官方页面和报道。
- 可信度：「确认」是读文件或跑命令亲眼看到的；「推断」是按条文推理的；「未验证」写明了缺什么。

严重度：**P0** 第一次对外分发之前必须改（仓库公开、TestFlight 外部测试、上架，哪个先到算哪个）；**P1** 收第一份外部贡献或第一次上架之前要改；
**P2** 建议改；**P3** 措辞与一致性。

## 结论

Gemini 那一轮把框架搭对了：对外纯 `GPL-3.0-only`；用 GPLv3 第 7 条从本项目这边给 libgit2 放行；对内用不对称的贡献者授权换取官方 App 的上架权；
名称与图标不随 GPL 授权。`LICENSE` 是原文。问题不在框架，在落地和几处条文：

| # | 问题 | 严重度 |
| --- | --- | --- |
| 1 | 打进 App 的几十个第三方包，许可声明被构建脚本删光，App 里也没有开源许可页 | P0 |
| 2 | Mermaid 里打包了 Eclipse ELK（`EPL-2.0 OR GPL-3.0-or-later`），白名单和 ADR 都没记 | P0 |
| 3 | App 里的法律声明只有一行，`APP_STORE.md` 承诺的「适当的法律声明」还没做 | P0 |
| 4 | 贡献者条款：三份副本不一致、没有版本号、渠道只到 App Store、没给以后加例外留口子、同意的证据偏弱 | P1 |
| 5 | 「不引入 LGPL」与 libgit2 自带的 LGPL-2.1+ 代码（xdiff）冲突 | P1 |
| 6 | 名称与商标：「未修改也要换名」写成了许可条件；名称都没注册；名称写死在源码里，占位图标还没有 | P1 / P2 |
| 7 | 上架合规：没有隐私清单（上传会被拒）、隐私政策、出口合规键；欧盟 DSA 要公开联系方式；中国大陆区的生成式 AI 申报 | P1 |
| 8 | 代码主要由 AI 写，著作权这块地基比想象的薄，商标就更要紧 | P2 |
| 9 | 15 个源文件缺 SPDX 头；两个 `package.json` 写着 ISC | P2 |
| 10 | `LINKING-EXCEPTION.md` 没覆盖修改过的 libgit2 | P2 |
| 11 | 每个版本的对应源码：libgit2 源码包没校验也没留副本 | P2 |
| 12 | 白名单太窄、ADR-009 的依赖表不全等措辞问题 | P3 |

---

## 一、对外分发之前必须改（P0）

### 1. 第三方许可声明被删掉了，App 里也没有（确认）

**现状。**

- `spikes/02-preview-web/build.mjs:23`、`spikes/03-language-service/build.mjs:20` 都设了 `legalComments: 'none'`，esbuild 删掉了所有包里的许可注释。
  `dist/preview.js`（约 410 KB）和 `dist/mdls.js`（约 1.2 MB）里一条版权或许可文字都没有。
- `preview.js` 里打进了 markdown-it 和它的依赖（linkify-it、mdurl、uc.micro、punycode.js、entities）、四个 markdown-it 插件、highlight.js、DOMPurify、yaml。
- 整文件复制进来的 `vendor/mermaid.min.js`（约 5.6 MB）末尾只留了 DOMPurify、lodash 和 cytoscape 里几段代码的注释。按锁文件，Mermaid 的依赖闭包有
  80 多个包（d3 全家、cytoscape、dagre-d3-es、KaTeX、chevrotain、elkjs、marked、roughjs 等，见附录 D）。
  `vendor/mathjax-tex-svg.js` 只剩 mhchem 的版权与 Apache 声明，MathJax 自己的版权声明不在；`vendor/github-markdown.css` 没有任何版权注释。
- `project.yml:22` 把整个 `dist/` 打进 App。App 的「关于」（`App/Sources/UI/SheetsView.swift:300-304`）只写了「开源许可证 GPL-3.0-only」；
  仓库里也没有第三方声明文件。

**为什么是问题。**

- MIT、ISC：版权声明和许可声明要随所有副本或主要部分一起提供。BSD-2/3-Clause：以二进制形式再分发，要在文档或随附材料里复制版权声明、条件和免责声明。
  Apache-2.0（MathJax、chevrotain，以及选 Apache 一侧的 DOMPurify）：要给接收者一份许可证全文，有 NOTICE 文件的要带上。EPL-2.0 见第 2 条。
- 仓库现在是私有的，还没有发生「分发」。仓库一公开，`dist/` 里这些压缩过的副本就跟着分发出去；App 装到别人手上（TestFlight 外部测试、上架）也一样。

**怎么改。**

1. 两个 `build.mjs` 打开 `metafile: true`，按实际打进包的文件列出包名。Mermaid、MathJax 这种整文件复制的，按它们自己的依赖树列；
   或者改成从 ESM 入口自己打包，这样也有 metafile。
2. 从 `node_modules` 收集每个包的 LICENSE（有 NOTICE 的一并收）生成 `THIRD-PARTY-NOTICES.md`，提交进仓库，也打进 App。
3. App 里加「设置 → 关于 → 第三方开源组件」：组件、版本、许可证，点开看全文（和第 3 条的法律信息页放在一起）。
4. `legalComments` 改成 `'linked'` 或 `'eof'`，留住包里自带的 `/*!`、`@license` 注释。多数 MIT 包没有这种注释，这只是补充，主力是第 2 步。
5. 加一个检查：metafile 里出现的包都必须在声明文件里，以后升级依赖不会漏。

### 2. Mermaid 里夹带了 Eclipse ELK，白名单和 ADR 都没有记（确认）

**现状。**

- 锁文件：`mermaid@12.4.1` 直接依赖 `elkjs ^0.12.0`，锁定的 `elkjs@0.12.2` 许可证写的是 `EPL-2.0 OR GPL-3.0-or-later`。
  Eclipse 的项目页说 ELK 从 0.12.0 起允许按 GPL-3.0 使用。
- `dist/vendor/mermaid.min.js` 里有几十处 `org.eclipse.elk.alg.layered` 之类的类名，ELK 被整个打进去了；Mermaid 自带的许可注释里没有 ELK，也没有 EPL。
- `AGENTS.md:50-52` 的白名单里没有 EPL；ADR-009 的依赖表（`docs/decisions.md:376`）把 Mermaid 归在「MIT、ISC、BSD」，没有 elkjs。
  第 5 条要求「每引入一个依赖，在 `docs/decisions.md` 记一笔」。

**为什么是问题（推断）。**

- 选 GPL-3.0-or-later：能并进本项目的 GPL-3.0-only 源码，但它是第三方 GPL 代码，官方 App 上架用不上：贡献者授权只覆盖贡献者自己的代码，第 5 条也写明不引入第三方 GPL。
- 选 EPL-2.0：EPL-2.0 第 3.2 条允许以目标码形式、按别的协议分发，条件是源码按 EPL 提供并告诉接收者到哪里取；所用协议代表全体贡献者排除担保和责任；
  不限制接收者对源码的权利。这些在 App Store 上做得到。所以官方 App 应按 EPL-2.0 使用 ELK，拿到公开源码的人仍可按 GPL-3.0-or-later 用。
- 不管选哪边，都要写进声明和 ADR。

**怎么改（二选一）。**

- A. 留着：ADR-009 加一行「elkjs｜EPL-2.0 OR GPL-3.0-or-later｜官方 App 按 EPL-2.0 使用」；第三方声明里放 EPL-2.0 全文和源码地址；`AGENTS.md` 第 5 条注明这一个例外。
  还有一处细节（推断）：EPL-2.0 第 3.2(b) 条要求分发所用的协议代表 ELK 的全体贡献者排除担保和责任，苹果的标准 EULA 只替开发者（Licensor）免责。
  要么在 App Store Connect 里改用自定义 EULA 补上这一句，要么请律师判断法律信息页里的声明够不够。
- B. 去掉：从 Mermaid 的 ESM 入口用 esbuild 自己打包，不打进 `elkjs`。Mermaid 自带回退：遇到没注册的排版引擎，记一条警告，改用默认的 dagre
  （打包好的 `mermaid.min.js` 里有这段逻辑）。所以写了 `layout: elk` 的图照样画得出来，只是排版不同。要让 ELK 不被注册或不被调用
  （比如渲染前把 `layout: elk` 改回默认值）；只把 `elkjs` 换成空模块、排版器照样注册的话，调用时大概会出错。具体做法未验证。
  按 ELK 代码在文件里的起止位置粗算，包能小约 1.4 MB（`mermaid.min.js` 共 5.8 MB）。
  GitHub 网页支不支持 `layout: elk` 没查到官方说法（未验证）；不支持的话，去掉反而和 GitHub 一致。

建议 B，除非确定要支持 ELK 布局。

### 3. App 里的法律声明不够，`APP_STORE.md` 的承诺还没兑现（确认）

**现状。** 「关于斟酌（MDMdE）」只有版本、编辑器内核和「开源许可证 GPL-3.0-only」三行（`SheetsView.swift:300-304`）。
`APP_STORE.md:52-55` 承诺官方 App Store 版本在 App 内展示「适当的法律声明」（Appropriate Legal Notices），并为每个版本公开对应源码；
按 `APP_STORE.md:11-14` 的定义，TestFlight 也算在「App Store」里。

**为什么是问题。**

- GPLv3 第 0 条定义的「适当的法律声明」是：显示版权声明；告诉用户本作品没有担保、可以按本许可证再分发；告诉用户怎样查看许可证。
  第 5(d) 条要求有交互界面的作品显示它们。作者对自己的代码不受这条约束，但 `APP_STORE.md` 公开承诺了。
- 推断：第 5(d) 条还规定，原程序的界面不显示这些声明，修改版也就不必显示。现在不加，别人的分支连「基于斟酌」和源码地址都可以一并去掉；加上之后，分支必须保留。
  如果还想要求分支保留「基于 MDMdE（Mr. Drinking）」这样的署名，可以按第 7(b) 条再加一条附加条款。

**怎么改。** 「关于」里加一个「法律信息」页，至少有：

- © 2026 Mr. Drinking；
- 一段话：斟酌是自由软件，按 GNU GPL 第 3 版（仅第 3 版）发布，附 libgit2 链接例外；没有任何担保；你可以按许可证再分发和修改它；
- 「GNU GPL 第 3 版全文」：把 `LICENSE` 打进包，离线能看；
- 「本版本的源代码」：指向这个版本的 Git 标签；
- 「名称与商标」：`TRADEMARKS.md` 的要点；
- 「第三方开源组件」：第 1 条生成的清单。

---

## 二、收第一份外部贡献、第一次上架之前要改（P1）

### 4. 贡献者条款的几处缺口（推断）

1. **三份副本，措辞不一，没有版本号。** 同一项授权在 `CONTRIBUTING.md:20-43`、`APP_STORE.md:24-33` 和 PR 模板第 18 行各写了一遍。
   PR 模板说同意的是「`CONTRIBUTING.md` 和 `APP_STORE.md` 里的条款」，两份不一致时以哪份为准没有写。已经能看到的差别：「App Store」的范围
   （`APP_STORE.md` 含 Apple 商务管理 / 自定 App 和「Apple 各平台」，`CONTRIBUTING.md` 只写了 TestFlight 和「其他 App Store 分发渠道」）；
   转授权（「sublicense or extend」对 PR 模板的「sublicense」）。以后改条款，也分不清谁同意的是哪一版。
   改法：正文只留一份（放 `CONTRIBUTING.md`，或单独一个 `CONTRIBUTOR-TERMS.md`），标版本号和日期；`APP_STORE.md` 和 PR 模板只引用版本号，不再复述。
2. **渠道只到 Apple 的 App Store。** iOS 17.4 起欧盟有其他应用商城，后来又有网页分发，这些渠道同样要过苹果的公证和条款。将来要走这些渠道，现在的授权覆盖不到贡献者的代码。
   改法：渠道写成「由 Apple 运营、授权或要求的、面向 Apple 平台的任何分发渠道（包括 App Store、TestFlight、自定 App、其他应用商城和网页分发）」。
3. **没给以后留口子。** 项目是 GPL-3.0-only，贡献者条款里没有再许可权。按 GPLv3 第 7 条第 2 段，附加许可只能加在「你有权许可的材料」上：
   以后要像 libgit2 那样为另一个库加例外，得逐个征得已有贡献者同意。ADR-009 说的「以后想放开随时能补一条声明」（对所有人的 App Store 许可），
   现有的「书面转授或扩展给第三方」大概能覆盖（推断），为别的库加例外则不在其内。
   改法：加一句「贡献者同意维护者为整个 MDMdE（含本贡献）增加 GPLv3 第 7 条的附加许可；贡献本身始终按 GPL-3.0-only 可得」。
4. **第三方材料。** 第 3 项要求贡献者「已取得按上述条件提交所需的全部许可」。贡献里夹带别人的 MIT 代码时，贡献者给不出 App Store 转授权，也不需要给（MIT 本来就允许）。
   现在的写法要么没人做得到，要么被忽略。
   改法：允许夹带白名单许可证下的第三方材料，在 PR 里写明来源和许可证；额外授权只及于贡献者自己的权利。
5. **没有「按原样提供」。** GPL 第 15、16 条的免责只管按 GPL 给出的授权；额外授权这一份没有免责，也没说贡献者不负支持义务。
   改法：照 Apache 贡献者协议第 7 条补一句「按原样提供」。
6. **被授权人是笔名加 GitHub 用户名。** 「Mr. Drinking (GitHub user `@Mr-Drinking`)」：用户名可以改；个人开发者账号在 App Store 上显示的卖家名是法定姓名
   （苹果的注册说明），卖家和被授权人在字面上对不上；以后转成公司账号，还要靠「继受人和受让人」接上。
   改法：定义「维护者」为持有 GitHub 账号 `Mr-Drinking`（数字 ID 176790195，改用户名也不变）的自然人，加上该人控制或书面指定为官方 App 发行方的法律实体，
   及其继受人和受让人。文中的「his successors」随之改成「the Maintainer's successors」。
7. **同意的证据偏弱。** PR 描述发出后作者自己还能改；用 API 或某些客户端开 PR 不会带出模板；一个 PR 有多个提交作者时，只有开 PR 的人勾了框。
   改法：用 CLA Assistant 一类的机器人（每个提交作者按 GitHub 账号签一次，记下时间和条款版本），或者要求每个提交带 `Signed-off-by`，
   并在 `CONTRIBUTING.md` 里写明这一行表示同意某一版条款。维护者合并前核对，签署记录长期保存。
8. **次要。** 中国著作权法里的署名权、修改权、保护作品完整权不能转让，官方 App 会改动贡献者的代码，可以加一句「在法律允许的范围内不主张」，
   署名以版本历史为准。准据法和争议解决也没写。这两项请律师定。

建议文本见附录 A。

### 5. 「不引入 LGPL」与 libgit2 自带的 xdiff 冲突（确认 + 推断）

**现状。**

- `spikes/04-libgit2-build/build-libgit2.sh:35-40` 把 libgit2 1.9.7 编成静态库，用内置的正则库和 zlib。
- Debian 为 libgit2 1.9 系列整理的逐文件版权清单：`deps/xdiff/*` 是 LGPL-2.1+（Davide Libenzi 等），其中 `xhistogram.c` 是 BSD-3-Clause；
  另有 BSD-2/3-Clause、MIT、CC0 的文件，libgit2 自己的许可说明里还有一段基于 Apache-2.0 代码的优先队列。
  Debian 剔除了 `deps/` 下的 llhttp、ntlmclient、pcre2、zlib，这些按上游各自的许可证（通常是 MIT、MIT、BSD-3-Clause、Zlib，本次没有逐一核对）。
  1.9.7 本身没有逐文件核对。
- libgit2 的链接例外只管 libgit2 自己的文件，管不到 xdiff。
- `AGENTS.md:52` 和 ADR-009（`docs/decisions.md:382`）写的是「不引入第三方 LGPL」，理由是静态链接难以满足重新链接。

**为什么是问题（推断）。**

- GPL 一侧没事：LGPL-2.1 第 3 条允许改按 GPL 第 2 版或更新版本使用，所以 LGPL-2.1+ 的代码能并进 GPLv3 作品。
- App Store 一侧：LGPL-2.1 第 6 条要求让用户能换掉库再重新链接。本项目全部源码公开，按 6(a) 提供完整的对应源码就能满足。
  和 GPL 一样，按自由软件基金会的看法，App Store 的使用规则与「不得附加限制」冲突；不过含 xdiff 的 libgit2 已经在 Working Copy 等多款 App Store 应用里，实际风险低。
- 真正的问题是规则与要做的事不一致：按字面，第 5 条就不许接 libgit2。

**怎么改。**

- 第 5 条和 ADR-009 改成「不引入第三方 LGPL；libgit2 内含的 xdiff（LGPL-2.1+）除外」，写明条件：每个版本公开完整对应源码（含所用 libgit2 的源码和构建脚本）；
  不改 xdiff，要改就公开改动；第三方声明里放 LGPL-2.1 全文。PR 模板第 20 行（「no third-party GPL or LGPL dependencies」）同步改。
- 阶段 2 接入时，以 libgit2 1.9.7 源码包里的许可说明和 `deps/` 为准再核一遍，每个组件写进第三方声明。
- 构建脚本的注释说结构参考了「公有领域」的 light-tech/LibGit2-On-iOS。它的许可证本次没有核实（这次的 GitHub 访问限定在本仓库）。
  脚本是自己写的、只参考了结构的话问题不大，正式工程之前确认一下。

### 6. 名称与商标（确认 + 推断）

1. **「未修改也要换名」写成了许可条件（推断）。** `TRADEMARKS.md:32-36`：无论是否修改，分发构建产物都「必须」换名换图标。
   GPLv3 第 7 条允许的附加条款里，7(c) 只针对修改版（要求修改版以合理方式标明与原版不同），7(e) 是不授予商标权。
   对未修改的构建提出的硬性要求，按附加条件看超出了这几项，第 7 条第 4 段把它算作「进一步限制」，接收者可以把这句删掉。
   能拦住未修改的构建继续用这些名字的，是商标法，不是 GPL。
   改法：分两层写。修改版按 7(c) 必须标明不同：不用这些名称和官方图标，不暗示官方；所有构建（改没改都一样）按 7(e) 不授予商标许可，
   用这些名称或官方图标发布要先取得书面许可，并写明「这是商标政策，不是 GPL 的附加条件，不限制复制、修改、分发代码的权利」。
   现在只引了 7(d)、7(e)，补上 7(c)。建议文本见附录 B。
2. **名称都没注册（P1）。** `TRADEMARKS.md` 声明的保护，在中国大陆主要靠注册商标；未注册的名称只能靠《反不正当竞争法》第 6 条，前提是「有一定影响」。
   ADR-009 提到了申请在先，又把名称与品牌当作 App Store 以外「主要的保护」，但没有对应的待办。
   改法：上架前在国家知识产权局的商标网查「斟酌」「MDMdE」在第 9 类（软件）、第 42 类有没有在先注册（未验证），能注册就申请。
   「斟酌」是常用词，能否核准要看在先情况和显著性，最好问代理机构。图标定稿后可以做作品登记。
3. **名称写死在源码里，占位图标还没有（P2）。** 「斟酌」出现在 `project.yml:38`、`InfoPlist.strings`、欢迎页标题、默认工作区「斟酌笔记」、
   设置里的「关于斟酌（MDMdE）」等多处，包名在 `project.yml:78`。别人合法分发修改版，得满仓库找着改。
   `AppIcon.appiconset` 里没有图片，`TRADEMARKS.md:22` 和 `AGENTS.md` 说的「开源占位图标」还不存在。
   改法：显示名、包名、图标集中到一个 `Config/Branding.xcconfig` 加一张字符串表；公开仓库默认用占位品牌，官方构建打包时注入正式名称和图标
   （Firefox 的官方品牌开关是同一个思路）。占位图标用自己画的、按 GPL 或 CC0 发布的简单图形。

### 7. 上架合规：文档里还没有的几项（确认 + 推断）

1. **隐私清单：没有它，上传会被拒（确认）。** 仓库里没有 `PrivacyInfo.xcprivacy`。App 用了两类要声明原因的接口：
   - `UserDefaults`（`AppModel.swift:217` 起多处、`WorkspaceStore.swift:126`、`DocumentSession.swift:423`）：
     `NSPrivacyAccessedAPICategoryUserDefaults`，原因 `CA92.1`（只读写本 App 自己的数据）。
   - 文件修改时间 `contentModificationDateKey`（`WorkspaceStore.swift:627`、`:738`，`DocumentSession.swift:300`，`SheetsView.swift:205`）：
     `NSPrivacyAccessedAPICategoryFileTimestamp`，原因 `C617.1`（App 容器里的文件，即默认工作区）和 `3B52.1`（用户通过文稿选择器授权的文件夹）；
     文稿信息页会把修改时间显示给用户（`SheetsView.swift:107-109`），所以还要加 `DDA9.1`（显示给用户，不出设备）。

   苹果文档：2024 年 5 月 1 日起，用了这些接口却没在隐私清单里写明原因的 App，App Store Connect 不收。清单里同时写 `NSPrivacyTracking` 为 false、收集的数据类型为空。
2. **隐私政策（推断）。** App Store 要求每个 App 都有隐私政策链接（审核指南 5.1.1；编号没有按 2026-10 版核对），首发又上中国大陆区。
   斟酌不收集数据，政策可以很短，但要写清楚：
   - 文稿只在本机和用户选的位置；
   - 预览遇到文档里的网络图片、音视频，会直接连那些服务器（`spikes/02-preview-web/public/index.html:8` 的内容安全策略是 `img-src *`、`media-src *`），对方能看到用户的 IP；
   - 阶段 2 起 Git 只连用户配置的远端，令牌存在钥匙串；GitHub 设备码登录只和 GitHub 通信。

   App Store Connect 的隐私标签填「不收集数据」。中国大陆对 App 内展示隐私政策的方式另有要求，未核实。
3. **出口合规（确认）。** Info.plist 里没有 `ITSAppUsesNonExemptEncryption`，每次上传都会被问。苹果文档：只用系统自带的加密（例如 URLSession 的 HTTPS）通常属于豁免，
   设为 `NO`；判断时要算上链接的第三方库。阶段 2 接入 libgit2（TLS 走系统的 Secure Transport）和 CryptoKit 签名后重新判断。
   苹果文档还提醒，用豁免加密的可能要向美国政府交年度自我分类报告，适不适用到时再确认（未验证）。
4. **欧盟 DSA 的经营者身份（确认 + 推断）。** 2025-02-17 起，没有申报经营者（trader）身份的 App 从欧盟商店下架。收费 App 的开发者大概率算经营者（推断）。
   个人开发者要提供地址（可以是邮政信箱）、电话和邮箱，并在欧盟商店的产品页上公开显示。
   这和「署名一律写 Mr. Drinking」直接相关：个人账号在 App Store 上的卖家名本来就是法定姓名，欧盟还要公开联系方式。
   上架前要定：不上欧盟区；用商务地址或信箱申报；或者以公司身份注册开发者账号。
5. **中国大陆区的生成式 AI 申报（推断）。** `docs/research/apple_platform.md:190` 记了：App Store Connect 要求中国大陆区的 App 申报是否提供生成式 AI 服务。
   首发（阶段 1）没有用到生成式 AI 的功能，申报「否」。提交说明生成（Foundation Models）排在阶段 2 的最后（`docs/scope.md:30`），
   到时在中国大陆区关掉、继续申报「否」风险最低。Apple 智能目前在国行设备上用不了，但 iOS 27.3 起会陆续开放（`docs/research/apple_platform.md:37`），
   做这个功能之前要重查 Foundation Models 在大陆能不能用、怎么申报。ICP 备案路线图里已经有了。
6. **界面照着 Safari 做（推断）。** ADR-006 写的是标签页总览「照抄 Safari」。审核指南 5.2.5 不许 App 与苹果自己的产品、界面「容易混淆地相似」，
   苹果的商标规定也不许在 App 的名称、图标和宣传里用 Safari。用系统控件做出 Safari 式的交互本身不是问题，审核看的是会不会让人误以为是苹果的 App。
   商店文案、截图、关键词里不出现 Safari 和它的图标；关键词里也不放 Obsidian、iA Writer、Typora 这些别家的名字（审核指南 2.3.7）。

---

## 三、建议改（P2）

### 8. AI 写的代码与著作权（推断）

**现状。** README 写的是「AI 编码代理写代码，一人把关验收」；28 个提交里有 20 个带 `Co-Authored-By: Claude …`。

**为什么值得注意。**

- 美国版权局 2025-01-29 的报告（Copyright and Artificial Intelligence, Part 2: Copyrightability）：完全由 AI 生成的内容不受著作权保护，只给提示词一般不够；
  人对 AI 产出的选择、编排、修改可以受保护，用 AI 辅助本身不妨碍保护。
- 中国：北京互联网法院 2023 年 11 月的李某诉刘某案认定，用 AI 生成的图片体现了人的智力投入（提示词、参数、反复调整和筛选），构成作品；
  之后的案件要求拿出生成过程的记录作证据。
- 本项目的 GPL、「只许官方 App 上架」以及向苹果发版权投诉，都以著作权为前提。AI 产出越多、人改得越少，这块地基越薄，各国的结论也不一样。
  所以第 6 条的商标更要紧。

**怎么做。**

- 保留人的创作证据：ADR、设计文档、审阅记录、改动说明，仓库里已经很多，保持下去；会话记录方便的话按版本存档。
- 发版权投诉时，主张人写的部分（设计、文档、界面文字、对代码的选择与编排、人工修改）以及整体作为汇编作品的权利。
- 「© 2026 Mr. Drinking」照写没有问题，但不要把它当作证明。
- 可以考虑办计算机软件著作权登记，作为证据；申请时如实说明开发方式。
- 审阅时留意 AI 有没有原样吐出别处的代码（尤其是 GPL 代码）；大段与已知项目相似的，查清来源。

### 9. 源文件头与 package.json（确认）

- 15 个属于正式工程或会打进 App 的源文件没有 SPDX 头（`AGENTS.md` 第 5 条要求有）：`Packages/MarkdownCore/Package.swift`；
  `Sources/MarkdownCore/` 下的 `CodeBlockMap`、`EmphasisRules`、`ListContinuation`、`OutlineScanner`、`SemanticStyle`、`TableFormatter`、
  `TextNormalizer`、`TextStatistics`；测试 `CodeBlockMapTests`、`MarkdownCoreTests`；`spikes/02-preview-web/src/preview.js`、`src/extra.css`、
  `public/index.html`、`public/demo.html`。JS 的头要写成 `/*! … */` 或带 `@license`，第 1 条改了 `legalComments` 之后才会留在产物里。
- `spikes/02-preview-web/package.json:14`、`spikes/03-language-service/package.json:14` 写的是 `"license": "ISC"`（npm 初始化时的默认值），也没有 `"private": true`。
  ADR-009 说别把 ISC 带进正式工程，可正式工程直接打包了实验 02 的产物。改成 `"license": "GPL-3.0-only"` 并加 `"private": true`，免得哪天误发布到 npm。
- 更根本的是正式工程依赖一个已冻结的实验目录（`project.yml:22`）。阶段 1 后期把预览页挪到正式目录（比如 `Web/Preview/`），许可声明的生成跟着它走。

### 10. `LINKING-EXCEPTION.md` 没覆盖修改过的 libgit2（推断）

`LINKING-EXCEPTION.md:10-12` 许可的是与「`libgit2` 库」链接。自由软件基金会给的范本写的是「该库（或该库的修改版）」。
libgit2 的链接例外规定，修改它的文件仍受 GPLv2 约束；哪天要给 libgit2 打补丁（iOS 构建、修 bug），链接修改版算不算在现在的字面之内，有争议。
改法：照范本补上「or a modified version of that library」，中文说明同步。建议文本见附录 C。

### 11. 每个版本的对应源码（推断）

`APP_STORE.md` 承诺为每个官方版本公开对应源码。按 GPLv3 第 6(d) 条的标准，源码要在需要的期限内一直取得到：

- 每次上传 App Store Connect 都打标签（如 `v0.1.3-4`），标签里要有构建脚本、`project.yml`、锁文件、前端源码和 `dist/`。
- 构建脚本从 GitHub 下载 libgit2 源码包（`build-libgit2.sh:22`），既不校验哈希，也没有自己的副本。阶段 2 起把源码包的 SHA-256 写进脚本，
  源码包作为附件挂在对应的 GitHub Release 上（xdiff 的 LGPL 也要求提供源码）。
- 官方图标和品牌素材不在 GPL 内，不属于要公开的部分（`TRADEMARKS.md` 已经这样写）。

---

## 四、措辞与一致性（P3）

- **白名单太窄。** `AGENTS.md` 第 5 条只列了 MIT、ISC、BSD、Apache-2.0、MPL-2.0。实际依赖里已经有 Unlicense（robust-predicates）、
  BSD-2-Clause（entities、css-select 等），ADR-009 的依赖表也没写全（chevrotain 是 Apache-2.0，KaTeX 在 Mermaid 里）。
  建议白名单写成 SPDX 标识：MIT、ISC、BSD-2-Clause、BSD-3-Clause（不含带广告条款的 BSD-4-Clause）、Apache-2.0、Zlib、BSL-1.0、0BSD、Unlicense、CC0-1.0、
  PSF-2.0、不带 Exhibit B 的 MPL-2.0；字体另列 OFL-1.1（ADR-008 提到以后要按需下载等宽中文字体；OFL 字体做子集算修改，声明了保留字体名的要改名）。
  ADR-009 的依赖表按锁文件重列一遍。
- **khroma。** Mermaid 的依赖 `khroma` 在 npm 元数据里没写许可证，上游仓库标的是 MIT（据第三方数据库，未逐字核对），生成声明时要手工确认。
- **代词。** `CONTRIBUTING.md:28`、`APP_STORE.md:25` 的「his successors and assigns」随第 4 条第 6 点一起改。
- **PR 模板的链接** 指向 `blob/main/…`，仓库公开后才打得开。私有期间不影响。

---

## 五、查过、没有问题的

- `LICENSE` 与 gnu.org 的 `gpl-3.0.txt` 逐字节相同（MD5 `1ebbd3e34237af26da5dc08a4e440464`）。
- 「仅第 3 版」的说法前后一致：README、`AGENTS.md`、SPDX 头和三份英文文件。
- 用 GPLv3 第 7 条给 libgit2 加例外的做法是对的：libgit2 自己的例外只解决它对宿主的要求，GPLv3 一侧仍要求整体按 GPLv3 授权，要由本项目这边放行。
- 不对称授权的结构自洽：对外纯 GPL，对内额外授权；`APP_STORE.md` 写明不给其他人自动许可。
- `App/` 下的 Swift 文件都有 SPDX 头，第三行同时指向两份附加条款文件。
- 样例文档（`samples/`）是自己写的或脚本生成的，图片是自己画的 SVG，可以随 App 分发。
- 调研笔记和 `docs/paper-lessons.md` 是转述加短引文，带来源，没有整段照搬（抽查，没有逐篇比对）。
- 没发现从 FSNotes 等项目复制的代码，`FormatToggle.swift` 只说参考了做法（抽查，没做代码相似度比对）。
- 签名团队 ID 不进仓库；没扫到令牌、私钥一类的东西。
- 预览页的内容安全策略不许加载外部脚本、不许发起连接，MathJax 关了菜单，不会去 CDN 取东西。

## 下一步（建议顺序）

1. 第 1、2、3 条一起做：生成第三方声明、处理 ELK、加法律信息页。
2. 隐私清单和 `ITSAppUsesNonExemptEncryption`（写进 `project.yml` 的 `info` 属性）。
3. 贡献者条款合并成一份 v1.1，换成签署机器人；`AGENTS.md` 第 5 条和 ADR-009 按第 5、12 条修订。
4. 商标检索与申请；定下欧盟区与卖家身份怎么办。
5. 律师审阅最终文本。

## 后续（2026-12-09）

作者 2026-12-08 拍板以后的处理，逐项记在 `docs/decisions.md` ADR-009 的「合规待办」里。按上面的步骤：

1. 做完了。法律信息页还没在模拟器上验收。
2. 做完了。
3. 条款合并成 1.1 版，`AGENTS.md` 第 5 条和 ADR-009 已修订；签署机器人在收第一份外部 PR 之前启用。
   附录 A 的著作人身权条款没有放进 1.1 版，留给律师定。
4. 卖家身份与欧盟区已定：个人账号，首发就上欧盟区，作者接受公开申报的联系方式（2026-12-09，见 `docs/roadmap.md`）。
   商标检索与申请还没做。
5. 还没做。

---

## 附录 A：贡献者条款建议文本（以英文为准）

起草建议，未经律师审阅。第 3 条（附加许可）和第 7 条（著作人身权）是可选项。

```
## Contributor Terms (version 1.1, 2026-MM-DD)

"Maintainer" means the individual who holds the GitHub account `Mr-Drinking`
(GitHub user ID 176790195) and publishes as "Mr. Drinking", any legal entity
that individual controls or designates in writing as the publisher of the
official MDMdE app, and their successors and assigns.

"Apple Distribution Channels" means any channel for distributing apps for
Apple platforms that is operated, authorized, or required by Apple, including
the App Store, TestFlight, Custom Apps, alternative app marketplaces, and web
distribution.

By submitting a contribution (a pull request, patch, documentation, or other
copyrightable material) to this project and confirming acceptance of these
terms, you agree that:

1. Outbound license. Your contribution is licensed under the GNU General
   Public License, version 3 only (`GPL-3.0-only`), together with the
   additional permission in `LINKING-EXCEPTION.md` and the additional terms in
   `TRADEMARKS.md`.

2. Additional grant. You grant the Maintainer a perpetual, worldwide,
   non-exclusive, royalty-free, irrevocable copyright license, and a license
   under your essential patent claims (as defined in section 11 of the GPL),
   to reproduce, modify, prepare derivative works of, compile, distribute,
   and make available your contribution and derivative works of it, as part
   of MDMdE or any app based on MDMdE, together with MDMdE's names, icon, and
   other branding assets, free of charge or for a fee, through Apple
   Distribution Channels under the terms those channels require,
   notwithstanding any conflict between those terms and the GPL; and to
   sublicense or extend these rights in writing to third parties for the same
   purposes.

3. Additional permissions. You permit the Maintainer to add, for MDMdE as a
   whole including your contribution, additional permissions under section 7
   of the GPL (for example, permission to link with a specific library). Your
   contribution always remains available under `GPL-3.0-only`.

4. Third-party material. If your contribution includes material that you did
   not create, you will identify it and its license in your pull request.
   Such material must be under a license allowed by rule 5 of `AGENTS.md`.
   The grants in sections 2 and 3 apply only to rights that you hold.

5. Your rights. You have the legal right to grant these licenses, including
   with respect to any rights of your employer or clients.

6. No warranty. Unless required by applicable law, you provide your
   contribution "AS IS", without warranties or conditions of any kind, and you
   are not obliged to provide support for it.

7. Moral rights. To the extent permitted by applicable law, you agree not to
   assert moral rights in your contribution against the Maintainer's exercise
   of the rights granted in section 2. Attribution is kept in the project's
   version history.

8. Version. These are version 1.1 of the Contributor Terms. Your contribution
   remains under the version you accepted when you submitted it.
```

`APP_STORE.md` 的「Official Distribution and Contributor Permission」一节改为一句引用：「Contributors grant the Maintainer the rights described in the
Contributor Terms (`CONTRIBUTING.md`).」PR 模板的勾选项改为「I agree to the Contributor Terms version 1.1」。

## 附录 B：`TRADEMARKS.md`「Rules for Distribution」建议文本

```
## Rules for Distribution

- **Modified versions (GPL section 7(c)).** If you distribute a modified
  version of MDMdE, in source or binary form, you must mark it in reasonable
  ways as different from the original: do not call it by any of the names
  listed above, do not use the official icon or other official branding
  assets, and do not suggest that it is the official app or that Mr. Drinking
  publishes or endorses it.
- **Trademark policy for all builds (GPL section 7(e)).** No trademark license
  is granted. Distributing a build of your own, modified or not, under any of
  the names above, or with the official icon or branding assets, requires prior
  written permission. This is a matter of trademark law, not an additional
  condition of the GPL: it does not limit your rights to copy, modify, and
  convey the code under the GPL.
- **Factual references.** You may state truthfully that your app is based on
  MDMdE, and you must keep the copyright and license notices that the GPL
  requires.
```

同时把开头「As permitted by section 7(d) and section 7(e)」改成「section 7(c), 7(d), and 7(e)」，中文说明同步。

## 附录 C：`LINKING-EXCEPTION.md` 建议文本

照自由软件基金会的范本改写，替换现在「Additional Permission」一节的第一段：

```
If you modify MDMdE, or any covered work, by linking or combining it with
`libgit2` (or a modified version of that library), containing parts covered
by the terms of the GNU General Public License, version 2, with the libgit2
Linking Exception, the copyright holders of MDMdE grant you additional
permission to convey the resulting work. Corresponding Source for a
non-source form of such a combination shall include the source code for the
parts of `libgit2` used as well as that of the covered work.

`libgit2` and the third-party components bundled with it remain under their
own licenses.
```

## 附录 D：随 App 分发或将要分发的第三方组件（按锁文件，2026-12-08）

以 esbuild 的 metafile 为准；下面按锁文件列，`@types/*` 只在编译时用，没有列。Mermaid 的依赖里有几个只在 Node 下用的包（commander、iconv-lite、tinyexec 等），
多半没有打进浏览器包，生成声明时以实际打包为准。

| 位置 | 组件 | 许可证 |
| --- | --- | --- |
| `dist/preview.js` | markdown-it 15.0.3、linkify-it、mdurl、uc.micro、punycode.js、markdown-it-footnote、markdown-it-front-matter、markdown-it-github-alerts | MIT |
| | entities 8.1.0 | BSD-2-Clause |
| | markdown-it-task-lists 2.1.1、yaml 2.9.1 | ISC |
| | highlight.js 11.12.0（`lib/common`，主题样式在 `preview.css` 里） | BSD-3-Clause |
| | DOMPurify 3.5.1 | MPL-2.0 OR Apache-2.0（选 Apache-2.0） |
| `vendor/github-markdown.css` | github-markdown-css 5.9.0 | MIT |
| `vendor/mathjax-tex-svg.js` | MathJax 3.2.2（含 mhchem 等扩展） | Apache-2.0 |
| `vendor/mermaid.min.js` | Mermaid 12.4.1 及依赖：MIT 34 个（含 KaTeX 0.18.10、cytoscape、dagre-d3-es、lodash-es、marked、roughjs、dayjs）、ISC 33 个（d3 全家等）、BSD-3-Clause 6 个（d3-ease、d3-sankey 等）、Apache-2.0 6 个（chevrotain）、Unlicense 1 个（robust-predicates）、DOMPurify | 见左 |
| | elkjs 0.12.2（Eclipse ELK） | EPL-2.0 OR GPL-3.0-or-later，见第 2 条 |
| | khroma 2.1.0 | npm 未声明，上游标 MIT |
| `dist/mdls.js`（语言服务，还没进正式工程） | vscode-markdown-languageservice、vscode-languageserver-*、vscode-uri、@vscode/l10n、node-html-parser、he、picomatch、path-browserify、markdown-it 及依赖 | MIT |
| | css-select、css-what、domhandler、domutils、domelementtype、nth-check、entities | BSD-2-Clause |
| | boolbase | ISC |
| libgit2（阶段 2） | libgit2 1.9.7 | GPL-2.0-only，附链接例外 |
| | xdiff | LGPL-2.1-or-later（`xhistogram.c` 为 BSD-3-Clause），见第 5 条 |
| | PCRE2、zlib、llhttp、ntlmclient 及其他内含文件 | BSD-3-Clause、Zlib、MIT 等，阶段 2 逐个核对 |

`path-browserify` 在 `package.json` 里是开发依赖，但构建时被替换进了 `mdls.js`，同样要列。
