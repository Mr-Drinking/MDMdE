# ADR-009 · 第三方声明

[返回ADR-009](README.md)

## 生成

（2026-12-09）两个 JS 构建都按 esbuild 的 metafile 列出真正打进产物的 npm 包，收集包里自带的许可证全文，生成供人阅读的声明。
包目录按解析软链接后的真实路径归并。同一份`highlight.js`既参与打包又提供配色，清单里只列一项，所在文件同时包含`preview.js`和`preview.css`。
不同实际目录里的包各自核对许可。若仍有重复的`名称@版本`，生成失败，保留原声明。写入前还要核对许可证全文与声明格式。
预览页写入`Web/Preview/THIRD-PARTY-NOTICES.md`，语言服务写入自身的`dist/THIRD-PARTY-NOTICES.md`。
App的「设置 → 关于 → 法律信息」读取随包分发的`Web/Preview/dist/third-party-notices.json`。打进来的包许可证不在白名单里、
或者包里找不到全文，构建失败（`scripts/third-party-notices.mjs`）。整文件复制的（MathJax、GitHub 样式、highlight.js 的配色）在构建脚本里手工列；
MathJax 文件里的字形另按原字体的许可证列成组件（`FONTS`、`GLYPHS_IN`，见[MathJax 字形的许可证](dependencies.md#mathjax-字形的许可证)）；
MathJax 预先打进自己文件里的别的 npm 包也单独列（`EMBEDDED`、`EMBEDDED_IN`）：`mathjax@4.1.3` 的 `input/tex/extensions/mhchem.js` 里嵌着
mhchemparser 4.2.1（Martin Hensel，Apache-2.0；文件中段保留着它的文件头，写着版本和版权），2026-12-13 补上，许可证全文取自 npm 包，
放在 `scripts/third-party-licenses/mhchemparser@4.2.1/`。复制的 MathJax 文件里，除了 MathJax 自己，只有这一处别人的版权注释（同日逐个文件查过）。
产物末尾保留各包自带的许可注释（`legalComments: 'eof'`）。这个生成器只管 npm 包，阶段 2 接入 libgit2 时，它和 xdiff 等组件的声明要另外加进来。

## 许可证判定、排序与离线校验

2026-12-16（修复重构计划 2C）：

- **MPL-2.0 的 Exhibit B 判定改准。** 标准 MPL-2.0 全文自带 Exhibit B 的模板（末尾的标题和那句声明），1.5、3.3、10.4 节也提到
  「Incompatible With Secondary Licenses」。原先按这两个词拦，凡是附了标准全文的包都会被拦下；当时附全文的只有 DOMPurify，它选的是 Apache-2.0，没走到这一步。
  现在只拦两种：SPDX 标识写成 `MPL-2.0-no-copyleft-exception` 的；许可证文本里真的附了那句声明的（去掉正文末尾的一处模板再找，折行、缩进、弯引号、
  源文件注释的前缀都认）。只看许可证文件证明不了源文件头里没附声明，所以选用 MPL-2.0 的包还要人工确认，按版本列进 `APPROVED_MPL_NO_EXHIBIT_B`，
  没列的构建失败；目前没有选用 MPL-2.0 的包。嵌在别的包里的组件（`EMBEDDED`）也做同样的检查，原先漏了。
- **OFL-1.1 只对字体放行。** `AGENTS.md` 第 5 条本来这么写，脚本的通用白名单和 `LegalNoticesTests` 却把它和 MIT 等放在一起：npm 包声明成 OFL-1.1 也能过。
  现在它和 `LPPL-1.3c` 一样只用于 `FONTS` 里的字形，npm 包声明成这两种都构建失败。
- **组件排序固定用英文的排序规则。** 不带参数的 `localeCompare` 跟着 `LC_ALL`、`LANG` 走（丹麦语把 `aa` 排在 `z` 后面），换个环境重新生成会和已提交的对不上。
  两个构建按新规则重新生成，已提交的声明一字未变，`LC_ALL=da_DK.UTF-8` 下也一样。
- **离线校验 `node scripts/third-party-notices.mjs --check`（Q2、Q8）。** 无需安装依赖。默认读取工作树里的预览页Markdown与JSON、语言服务Markdown，也可以指定文件，JSON跟在对应的Markdown后面。
  检查组件标识唯一、排序和格式、许可证白名单（字体项按`FONTS`核对）、全文非空及两种格式内容一致。有问题退出码为1。
  单看声明无法发现整项遗漏。预览页还要按[构建与验证](../../../Web/Preview/README.md#构建与验证)从源码重建比对。
  测试在 `scripts/third-party-notices.test.mjs`，标准 MPL-2.0 全文的样本在 `scripts/fixtures/MPL-2.0.txt`（原样取自 npm 包 dompurify@3.5.1 的 `LICENSE-MPL`）。
