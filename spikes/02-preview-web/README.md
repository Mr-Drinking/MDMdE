# 实验 02：预览管线（WKWebView 里的 markdown-it）

**状态：已在无头 Chromium 里实测通过。** 还需要在真机的 WKWebView 里复核四件事（见文末）。

## 实测结果（2026-12-05，Linux 上的 Chromium，开启 JIT）

| 项目 | 结果 |
| --- | --- |
| 需求覆盖 | YAML 头表格、任务列表、表格、脚注、行内与块级公式、`math` 代码块、两张 Mermaid 图、代码着色、`kbd` / `sub` / `sup` / `details`、提示块、本地图片，全部渲染成功 |
| CJK 强调 | `这是**“重点”**后文` 按规范保持原样；`<strong>` 写法生效 |
| 中文不做斜体 | `*中文强调*` 里的汉字保持直立（斜体与正体的截图逐像素相同），`*English*` 仍是斜体；`<i>`、`<cite>` 里的汉字同样直立；四个公式的渲染不受影响。对照组：去掉这条样式后，汉字会被浏览器推斜 |
| 滚动同步 | 跳到指定源码行后，对应标题距视口顶部 0.39 像素；反查行号误差 0.014 行；带小数的行号可以往返 |
| 过滤 | `<script>`、`onerror`、`javascript:` 链接、`<iframe>` 全部被去掉，恶意代码没有执行；去掉内容安全策略复测结果相同 |
| 长文 | 10.8 万字符的文档，生成 HTML 约 35 到 70 毫秒 |
| 体积 | `preview.js` 936 KB（压缩后 296 KB）；`mermaid.min.js` 5.6 MB（压缩后 1.6 MB），只在文档含 mermaid 代码块时加载 |
| 主题 | 浅色、深色跟随系统；纯黑通过 `MDPreview.setOLED(true)` 切换 |

截图在 `screenshots/`。

## 怎么跑

```bash
npm install
```

```bash
node build.mjs
```

```bash
node test/verify.mjs
```

想用手试滚动同步，起一个静态服务后打开演示页（左边的文本框代表原生编辑器）：

```bash
npx --yes http-server dist -p 8123 -c-1
```

然后访问 `http://127.0.0.1:8123/demo.html`。

## 踩到的两个坑（已处理，接入时别再踩）

1. **Mermaid 源码不能放进 HTML 属性。** DOMPurify 会删掉值里含 `-->` 的属性，而那正是 Mermaid 的箭头。
   现在源码放在 `<pre>` 的文本节点里。
2. **设置 `<base>` 之后，页内锚点会跳走。** 为了让相对路径的图片能解析，页面用 `<base>` 指向文档所在目录；
   这会让 `#fn1` 这类脚注链接解析到别的地址，所以点按由脚本接管，自己滚动。

## 原生端怎么接

- `dist/` 整个目录放进 App 包，用自定义协议（`WKURLSchemeHandler`）提供给 WKWebView。
- 渲染：`MDPreview.render(markdown, { line })`；编辑器滚动时：`MDPreview.scrollToLine(line)`，`line` 可带小数。
- 页面回传：`webkit.messageHandlers.preview` 收到 `{ type: 'scroll' | 'link' | 'rendered' | 'ready' }`。
- 需求里的三个选项：打开预览时传一次 `line`，即「打开时同步进度」；双向持续传，即「进度一直绑定」；
  不传，即独立存在。
- 中西文之间的间距靠样式表里的 `text-autospace: normal`（Safari 18.4 起支持），代码块除外。这样预览与编辑器里系统排版的效果一致，源文件不被改动。
- 中文不做斜体（ADR-013）靠样式表里的 `font-synthesis-style: none`：字体没有斜体字形时，浏览器不再把字形推斜。
  西文字体有真斜体，不受影响。
- 上线时把内容安全策略里 `img-src` 和 `media-src` 的 `*` 换成工作区文件的自定义协议，`*` 不包含自定义协议。

## 还要在真机上复核

1. iOS 27 对非安全来源的页面停用 JIT，自定义协议的页面是否受影响没有资料；它决定 Mermaid 的渲染耗时
   （这里测到两张图约 480 毫秒，是开启 JIT 的数字）。
2. 视频拖动进度需要分段请求，经 `WKURLSchemeHandler` 是否正常。
3. 预览进程因内存被系统终止后的重新载入。
4. 中文不做斜体：这里用的是文泉驿正黑，真机上是苹方。确认 `*中文*` 在 WKWebView 里保持直立、`*English*` 是斜体。

这四项都由实验 06（`spikes/06-device-bench`）在原生宿主里自动测，装到 iPad 上点一次「全部运行」就有数字。

## 原生宿主里的结果（2026-12-06，模拟器，见实验 06）

`dist/` 经自定义协议 `mdpreview://app/` 载入 WKWebView：页面正常就绪，内容安全策略的 `'self'` 认这个来源。
第 2、3、4 项在模拟器上都正常（分段请求全部 206 且拖动准确；杀掉网页进程后约 0.7 秒恢复到原来的行；汉字不变斜）。
第 1 项模拟器回答不了：模拟器里所有环境都有 JIT。数字见实验 06 的 README。接入时要注意的两点：

- **DOMPurify 会删掉自定义协议的绝对地址。** `<img src="mdpreview://…">`、`<video src="mdpreview://…">`、`![](mdpreview://…)`
  过滤后都没有了 `src`（在预览页里实测）。文档用相对路径就没事；要让原生端改写成绝对地址，得给 DOMPurify 设 `ALLOWED_URI_REGEXP`。
- **程序滚动不一定立刻生效。** 在 WKWebView 里，刚载入的页面中的程序滚动、连着两次不等待的程序滚动，偶尔要零点几秒才到位，
  中间可能回跳到旧位置（模拟器上各见过一次）。`scrollToLine` 之后只忽略 200 毫秒内的滚动事件，真机上若常见回跳，这个窗口不够。

调研细节见 `docs/research/preview_and_language_service.md`。
