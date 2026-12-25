// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

#if canImport(JavaScriptCore)
import Foundation
import JavaScriptCore

/// 在后台把一篇文稿的链接和锚点算出来：跑的是预览的那套解析（`Web/Preview/dist/links.js`），在自己的队列上，不占主线程。
///
/// 文稿可能来自别人，脚本只收一段文字、只交回 JSON，不给它读文件、连网络的函数。
@available(macOS 14, iOS 17, *)
public actor LinkAnalyzer {
    private let queue = DispatchSerialQueue(label: "mdmde.link-analyzer", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let script: URL
    /// 第一次用时才载入。
    private var analyze: JSValue?

    /// `script`：打进 App 包的 `links.js`。
    public init(script: URL) { self.script = script }

    /// 正文的换行要是 LF（读盘、编辑器里都是）。脚本载入不了、算不出时为空，不等于没有链接。
    public func analysis(of text: String) -> LinkAnalysis? {
        guard !Task.isCancelled, let analyze = analyze ?? load(),
              let result = analyze.call(withArguments: [text]), result.isString, let json = result.toString()
        else { return nil }
        return try? JSONDecoder().decode(LinkAnalysis.self, from: Data(json.utf8))
    }

    private func load() -> JSValue? {
        guard let source = try? String(contentsOf: script, encoding: .utf8), let context = JSContext() else { return nil }
        context.evaluateScript(source, withSourceURL: script)
        guard let function = context.objectForKeyedSubscript("MDLinks")?.objectForKeyedSubscript("analyze"), function.isObject else {
            return nil
        }
        analyze = function
        return function
    }
}
#endif
