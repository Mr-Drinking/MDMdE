# 实验 03：链接语言服务（vscode-markdown-languageservice）

**状态：已在真正的 JavaScriptCore 上实测通过**（Linux 上 WebKitGTK 的 `jsc`，关闭 JIT 模拟 App 内的环境）。
之前「JavaScriptCore 没有实测过」的疑问可以消除；剩下的是在 iPhone 上复测一次耗时。

## 实测结果（2026-12-05，1,000 篇笔记的内存工作区，x86 服务器）

| 操作 | V8 开 JIT | V8 关 JIT | JavaScriptCore 开 JIT | JavaScriptCore 关 JIT |
| --- | ---: | ---: | ---: | ---: |
| 首次索引加标题搜索 | 125 ms | 385 ms | 94 ms | 429 ms |
| 路径补全 | 12.5 ms | 17.5 ms | 14.7 ms | 26.1 ms |
| 标题锚点补全 | 0.6 ms | 0.6 ms | 0.7 ms | 0.8 ms |
| 大纲 | 0.1 ms | 0.1 ms | 0.2 ms | 0.2 ms |
| 断链检查 | 2.5 ms | 2.4 ms | 4.7 ms | 5.4 ms |
| 移动文件后的引用修改 | 见下 | 见下 | 209 ms | 604 ms |

V8 的测试脚本在改名之前先跑了一次「反向链接」（89 / 364 毫秒），链接索引已经建好，所以随后的改名只要
3.6 / 13 毫秒；JavaScriptCore 的脚本没有这一步，改名那一行包含了建索引的时间。

打包结果 `dist/mdls.js` 是 1.2 MB（压缩后 257 KB），不需要任何 Node 或浏览器的全局对象。

## 怎么跑

```bash
npm install
```

```bash
node build.mjs
```

```bash
node test/bare-vm.test.mjs 1000
```

```bash
node --jitless test/bare-vm.test.mjs 1000
```

在 Linux 上用真正的 JavaScriptCore（`apt install libjavascriptcoregtk-bin`）：

```bash
jsc --useJIT=false test/jsc-driver.js
```

## 踩到的一个坑（已处理）

**语言服务用的 Markdown 解析器必须识别 YAML 头。** 否则「`title: …` 加一行 `---`」会被当成二级标题，
混进大纲和锚点补全。`src/bridge.js` 里已经给 markdown-it 加了 front matter 插件。

## 结构

- `src/bridge.js`：桥接层。宿主只要提供四个同步函数（读文件、列出 Markdown 文件、查状态、读目录），
  就能调用补全、改名同步引用、大纲、断链检查、反向链接、全工作区标题搜索。
- `host-swift/MarkdownLanguageService.swift`：用 `JSContext` 承载它的宿主示例。**只通过了语法检查，未编译。**
- `test/`：内存工作区生成器和两套测试脚本。

## 接下来

1. 在真机上用 `host-swift` 的宿主跑同一套操作，记录耗时。
2. 决定未保存的缓冲区内容怎么同步给语言服务（`didChange(url, text:)` 已经留了口子）。
3. 大型工作区的首次索引要放到后台，并缓存结果。

调研细节见 `docs/research/preview_and_language_service.md`。
