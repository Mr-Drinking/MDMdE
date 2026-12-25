// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 当场跑预览的解析器取答案，不存成文件：`Web/Preview/dist/links.js` 和预览页用的是同一份 `src/markdown.mjs`，
// 升级 markdown-it、改了解析规则，重新生成产物以后这里就按新的比，不会因为忘了重新取答案而漏掉；随机文稿也不限于存下来的那几篇。
#if canImport(JavaScriptCore)
import JavaScriptCore
import XCTest

enum PreviewParser {
    static let repository = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../..").standardizedFileURL

    /// 跑一个 JavaScript 函数。`script` 里解析器是 `MDLinks.md`，收一个数组，交回写成 JSON 的答案。
    static func run<Answer: Decodable>(_ script: String, _ inputs: [Any]) throws -> [Answer] {
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(try String(contentsOf: repository.appending(path: "Web/Preview/dist/links.js"), encoding: .utf8))
        let json = context.evaluateScript(script)?.call(withArguments: [inputs]).toString()
        XCTAssertNil(context.exception, "\(context.exception!)")
        return try JSONDecoder().decode([Answer].self, from: Data(XCTUnwrap(json).utf8))
    }
}
#endif
