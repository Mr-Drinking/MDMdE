# ADR-009 · 第三方声明

[返回ADR-009](README.md)

声明的生成和校验都在`scripts/third-party-notices.mjs`，只管npm包。阶段2接入libgit2时，它和xdiff等组件的声明要另外加进来。

## 生成

- 预览页和语言服务的构建都按esbuild的metafile列出真正打进产物的npm包，收集包里自带的许可证全文，生成供人阅读的声明。预览页写入`Web/Preview/THIRD-PARTY-NOTICES.md`，语言服务写入自身的`dist/THIRD-PARTY-NOTICES.md`。App的「设置 › 关于斟酌 › 法律信息」读取随包分发的`Web/Preview/dist/third-party-notices.json`。
- 包目录按解析软链接后的真实路径归并。同一份`highlight.js`既参与打包又提供配色，清单里只列一项，所在文件同时包含`preview.js`和`preview.css`。不同实际目录里的包各自核对许可。
- 整文件复制的（MathJax、GitHub样式、highlight.js的配色）在构建脚本里手工列。
- npm包没带许可证全文的，从上游取来放在`scripts/third-party-licenses/<名称>@<版本>/`，来源和取得日期记在`SUPPLIED_TEXTS`。
- MathJax文件里的字形另按原字体的许可证列成组件（`FONTS`、`GLYPHS_IN`），见[MathJax字形的许可证](dependencies.md#mathjax字形的许可证)。
- MathJax预先打进自己文件里的别的npm包也单独列（`EMBEDDED`、`EMBEDDED_IN`）。`mathjax@4.1.3`只有一处：`input/tex/extensions/mhchem.js`里嵌着mhchemparser 4.2.1（Martin Hensel，Apache-2.0；文件中段保留着它的文件头，写着版本和版权）。复制的其他MathJax文件逐个查过，没有别人的版权注释。许可证全文取自npm包，放在`scripts/third-party-licenses/mhchemparser@4.2.1/`。
- 产物末尾保留各包自带的许可注释（`legalComments: 'eof'`）。
- 组件排序固定用英文的排序规则（`compareComponents`）。不带参数的`localeCompare`跟着系统的语言环境走，换个环境重新生成会和已提交的对不上。

## 构建时拦什么

有下面任何一种情况，构建失败，保留原来的声明：

- 打进来的包许可证不在白名单里，或者包里找不到全文、也没有补上。
- npm包声明成`OFL-1.1`或`LPPL-1.3c`。这两种只用于`FONTS`里的字形。
- MPL-2.0的包带Exhibit B，或者没有人工确认过。标准的MPL-2.0全文自带Exhibit B的模板（末尾的标题和那句声明），1.5、3.3、10.4节也提到「Incompatible With Secondary Licenses」，所以不按关键词判断，只拦两种：SPDX标识写成`MPL-2.0-no-copyleft-exception`的；许可证文本里真的附了那句声明的（去掉正文末尾的一处模板再找，折行、缩进、弯引号、源文件注释的前缀都认）。只看许可证文件证明不了源文件头里没附声明，所以选用MPL-2.0的包还要人工确认，按版本列进`APPROVED_MPL_NO_EXHIBIT_B`；目前没有这样的包。嵌在别的包里的组件（`EMBEDDED`）做同样的检查。
- `mathjax`、`@mathjax/`下的包升级了版本，没有列进`GLYPHS_IN`、`EMBEDDED_IN`。
- 有重复的`名称@版本`，或者许可证全文、声明格式核对不过。

## 离线校验

- `node scripts/third-party-notices.mjs --check`不用安装依赖。默认读取工作树里的预览页Markdown与JSON、语言服务Markdown，也可以指定文件，JSON跟在对应的Markdown后面。有问题退出码为1。
- 检查组件标识唯一、排序和格式、许可证白名单（字体项按`FONTS`核对）、全文非空及两种格式内容一致。
- 单看声明无法发现整项遗漏。预览页还要按[构建与验证](../../../Web/Preview/README.md#构建与验证)从源码重建比对。
- 测试在`scripts/third-party-notices.test.mjs`，标准MPL-2.0全文的样本在`scripts/fixtures/MPL-2.0.txt`（原样取自npm包dompurify@3.5.1的`LICENSE-MPL`）。
