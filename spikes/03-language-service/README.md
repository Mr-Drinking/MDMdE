# 实验 03：链接语言服务（vscode-markdown-languageservice）

**状态：已在真正的 JavaScriptCore 上实测通过**（Linux 上 WebKitGTK 的 `jsc`，关闭 JIT 模拟 App 内的环境）。
之前「JavaScriptCore 没有实测过」的疑问可以消除。2026-12-06 又在 iPhone 13 mini 的 App 里经 Swift 宿主复测，
耗时与 Linux 上关闭 JIT 相当（见文末「真机上的结果」）。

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
- `host-swift/MarkdownLanguageService.swift`：用 `JSContext` 承载它的宿主示例。2026-12-06 起由实验 06 直接编译，
  在模拟器上跑通了全部操作（见下）。
- `test/`：内存工作区生成器和两套测试脚本。

## Swift 宿主在模拟器上的结果（2026-12-06，见实验 06）

实验 06（`spikes/06-device-bench`）把 `host-swift` 的原文件编进一个 App，在缓存目录写出与 `make-workspace.js` 相同的
1,000 篇笔记，经宿主读磁盘跑同一套操作：首次索引加标题搜索 90 ms，路径补全 9 ms，断链检查 2 ms，移动文件后的引用修改 101 ms，
结果全部正确；App 进程多用约 120 MB。模拟器的 JSContext 有 JIT，这些不是真机的数字。宿主为此改了两处：

- 列出 Markdown 文件时由工作区根目录拼相对路径，不用文件枚举器给的绝对 URL。真机上 `/var` 是 `/private/var` 的符号链接，
  两种前缀混用时语言服务会把同一个文件当成两个（防御性修改，真机上是否出现未验证）。
- 加了 `collectGarbage(completion:)`，收到内存警告时可以调用；实测调用后 `phys_footprint` 不会立刻下降。

## 真机上的结果（2026-12-06，iPhone 13 mini，iOS 27.3，见实验 06）

同一套操作经 `host-swift` 的宿主读磁盘：首次索引加标题搜索 494 ms，路径补全 32 ms（再补一次仍是 32 ms），
标题锚点补全 0.7 ms，大纲 0.2 ms，断链检查 3.5 ms，移动文件后的引用修改 565 ms，结果全部正确。
真机上的 JSContext 没有 JIT（实验 06 的小基准比开 JIT 的网页慢约 10 倍），这些数字与上表 Linux 上关闭 JIT 的 jsc 相当。
App 进程只多用约 23 MB（模拟器上是约 120 MB，模拟器的内存数字不能代表真机）。iPad 还没测。

## 接下来

1. ~~在真机上用 `host-swift` 的宿主跑同一套操作，记录耗时。~~ 2026-12-06 已在 iPhone 13 mini 上跑过，见上一节。
2. 决定未保存的缓冲区内容怎么同步给语言服务（`didChange(url, text:)` 已经留了口子）。
3. 大型工作区的首次索引要放到后台，并缓存结果。

调研细节见 `docs/research/preview_and_language_service.md`。
