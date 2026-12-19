# ADR-004 链接语言服务的运行环境：JSContext（已验证，iPhone 真机已复核）

[返回技术决策目录](../decisions.md)

**结论。** `vscode-markdown-languageservice` 打成一个脚本，放进后台队列上的 `JSContext`，由 Swift 提供文件访问。

**已验证。** 见 `spikes/03-language-service/README.md`：在真正的 JavaScriptCore 上关闭 JIT，1,000 篇笔记
首次索引约 0.43 秒，路径补全约 26 毫秒，补全、锚点、大纲、断链检查、移动文件后的引用修改全部正确。

**备选。** 放进隐藏的 WKWebView（有 JIT，但多一个进程，通信是异步的）。目前看不需要。

**边界。** 只处理标准 Markdown 链接，不处理 `[[维基链接]]`。App 外发生的改名只能在重扫时推断。

**实验后填写**（2026-12-06，iPhone 13 mini，iOS 27.3（24C5058a），Release 构建；iPad 还没跑。工具是实验 06，`spikes/06-device-bench`）。
`host-swift` 的宿主编译通过；1,000 篇笔记写在磁盘上，由宿主读文件，全部操作结果正确。App 内的 JSContext 没有 JIT（见 ADR-003），
速度与实验 03 在 Linux 上关闭 JIT 的 jsc 相当。
真机上首次索引：494 ms（含经 Swift 宿主读 1,000 个文件；Linux 上关闭 JIT 是 429 ms）　补全：路径补全 32 ms，再补一次仍是 32 ms；
标题锚点补全 0.7 ms，大纲 0.2 ms，断链检查 3.5 ms；移动文件后的引用修改 565 ms（含第一次建链接索引）
　内存：App 进程多用约 23 MB（其中建 JSContext 并载入脚本约 9 MB），各步骤期间最高 52.7 MB；离系统给本进程的上限还有约 2 GB
（4 GB 内存的 iPhone）。模拟器上多用约 120 MB，不能代表真机
　结论：JSContext 够用，不必换成隐藏的 WKWebView。首次索引和移动文件后的引用修改各约半秒，要放在后台并缓存索引；
补全和断链检查在输入时直接算就行。5,000 篇和「内存工作区」模式没在真机上测，模拟器上的数字见实验 06 的 README。
