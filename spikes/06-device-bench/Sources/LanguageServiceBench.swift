// 链接语言服务（实验 03）的真机复核。两种工作区：
// - 磁盘：在缓存目录里写出 1,000 篇笔记，用实验 03 的 Swift 宿主（host-swift/MarkdownLanguageService.swift）读文件。
//   这是 App 里真正会走的路径，耗时包含 JavaScript 回调 Swift 读文件。
// - 内存：直接在 JSContext 里运行实验 03 的 test/make-workspace.js，步骤与 test/jsc-driver.js 相同，
//   只量 JavaScriptCore 本身，能与 README 里 Linux 上 jsc 的数字直接对照。
// 两种都量：首次索引、路径补全、锚点补全、大纲、断链检查、移动文件后的引用修改，以及进程内存。
import JavaScriptCore
import SwiftUI

/// 生成与 make-workspace.js 完全相同的工作区，写到磁盘上。
enum WorkspaceGenerator {
    static func make(noteCount n: Int, at root: URL) throws {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: root)
        for folder in ["notes", "journal", "projects/alpha", "assets"] {
            try fileManager.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        func folderOf(_ i: Int) -> String { i % 3 == 0 ? "notes" : (i % 3 == 1 ? "journal" : "projects/alpha") }
        func rel(_ fromFolder: String, _ toPath: String) -> String {
            String(repeating: "../", count: fromFolder.split(separator: "/").count) + toPath
        }
        let filler = String(repeating: "这是一段用来撑长度的正文。", count: 40)
        for i in 0..<n {
            let folder = folderOf(i)
            let j = (i * 7 + 3) % n
            let k = (i * 13 + 5) % n
            let text = "---\ntitle: 笔记 \(i)\n---\n\n# 笔记 \(i)\n\n"
                + "正文第一段，链接到[另一篇](\(rel(folder, folderOf(j) + "/note-\(j).md"))#小节-a)"
                + "和[第三篇](\(rel(folder, folderOf(k) + "/note-\(k).md")))。\n\n"
                + "## 小节 A\n\n\(filler)\n\n"
                + "## 小节 B\n\n![图](\(rel(folder, "assets/pic-\(i % 20).png")))\n"
            try Data(text.utf8).write(to: root.appending(path: "\(folder)/note-\(i).md"))
        }
        for a in 0..<20 { try Data().write(to: root.appending(path: "assets/pic-\(a).png")) }
        try Data("# 中文文件名\n\n回到[第一篇](./note-0.md)。\n".utf8).write(to: root.appending(path: "notes/中文 笔记.md"))
        try Data("# Scratch\n\n路径补全：[a](./notes/\n\n锚点补全：[b](#\n\n断链：[c](./missing.md)\n".utf8)
            .write(to: root.appending(path: "scratch.md"))
    }
}

/// 两种工作区的共同接口。时间在服务队列上的回调里就截止，不含回到主线程和 Swift 侧解析 JSON 的时间。
protocol BenchLanguageService: AnyObject {
    func uri(_ relativePath: String) -> String
    func call(_ method: String, params: [String: Any]) async throws -> (json: Data, ms: Double)
    /// 把文件从 old 移到 new（相对工作区的路径），通知服务，返回需要同步修改的引用
    func move(_ old: String, to new: String) async throws -> (json: Data, ms: Double)
    func collectGarbage() async
}

final class DiskLanguageService: BenchLanguageService {
    let root: URL
    let service: MarkdownLanguageService

    init(root: URL, script: URL) throws {
        self.root = root
        service = try MarkdownLanguageService(workspaceRoot: root, bundleScript: script)
    }

    func uri(_ relativePath: String) -> String {
        root.appending(path: relativePath).absoluteString
    }

    func call(_ method: String, params: [String: Any]) async throws -> (json: Data, ms: Double) {
        let start = now()
        return try await withCheckedThrowingContinuation { continuation in
            service.call(method, params: params) { result in
                let elapsed = now() - start
                continuation.resume(with: result.map { ($0, elapsed) })
            }
        }
    }

    func move(_ old: String, to new: String) async throws -> (json: Data, ms: Double) {
        let from = root.appending(path: old)
        let to = root.appending(path: new)
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: from, to: to)
        let start = now()
        return try await withCheckedThrowingContinuation { continuation in
            service.renamed(from: from, to: to) { result in
                let elapsed = now() - start
                continuation.resume(with: result.map { ($0, elapsed) })
            }
        }
    }

    func collectGarbage() async {
        await withCheckedContinuation { continuation in
            service.collectGarbage { continuation.resume() }
        }
    }
}

/// 内存工作区：make-workspace.js 与 mdls.js 放进同一个 JSContext，宿主函数由脚本自己提供。
final class InMemoryLanguageService: BenchLanguageService {
    private let queue = DispatchQueue(label: "in-memory-language-service", qos: .userInitiated)
    private var context: JSContext!
    private(set) var generationMs: Double = 0
    private(set) var scriptMs: Double = 0

    init(noteCount: Int, generator: URL, script: URL) throws {
        let generatorSource = try String(contentsOf: generator, encoding: .utf8)
        let scriptSource = try String(contentsOf: script, encoding: .utf8)
        var failure: String?
        queue.sync {
            context = JSContext(virtualMachine: JSVirtualMachine())
            context.exceptionHandler = { _, value in failure = value?.toString() ?? "未知异常" }
            context.evaluateScript(generatorSource, withSourceURL: generator)
            var start = now()
            context.evaluateScript("var W = makeWorkspace(\(noteCount)); globalThis.MDLSHost = W.host;")
            generationMs = now() - start
            start = now()
            context.evaluateScript(scriptSource, withSourceURL: script)
            context.evaluateScript("MDLS.init({ rootUri: W.root });")
            scriptMs = now() - start
        }
        if let failure { throw BenchError.failed("脚本异常：\(failure)") }
    }

    func uri(_ relativePath: String) -> String {
        "file:///ws/" + relativePath
    }

    func call(_ method: String, params: [String: Any]) async throws -> (json: Data, ms: Double) {
        let body = try JSONSerialization.data(withJSONObject: params)
        let json = String(decoding: body, as: UTF8.self)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                let start = now()
                var resumed = false
                let callback: @convention(block) (JSValue, JSValue) -> Void = { error, result in
                    guard !resumed else { return }
                    resumed = true
                    let elapsed = now() - start
                    if !error.isNull, !error.isUndefined {
                        continuation.resume(throwing: BenchError.failed(error.toString() ?? "脚本出错"))
                    } else {
                        continuation.resume(returning: (Data((result.toString() ?? "null").utf8), elapsed))
                    }
                }
                context.objectForKeyedSubscript("MDLS")
                    .invokeMethod("call", withArguments: [method, json, unsafeBitCast(callback, to: AnyObject.self)])
                if !resumed {
                    resumed = true
                    continuation.resume(throwing: BenchError.failed("\(method) 没有在调用返回前完成（Promise 未被执行）"))
                }
            }
        }
    }

    func move(_ old: String, to new: String) async throws -> (json: Data, ms: Double) {
        let from = uri(old)
        let to = uri(new)
        _ = queue.sync {
            context.evaluateScript("""
                W.rename('\(from)', '\(to)');
                MDLS.didDelete('\(from)');
                MDLS.didCreate('\(to)');
                """)
        }
        return try await call("renameFiles", params: ["renames": [["oldUri": from, "newUri": to]]])
    }

    func collectGarbage() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                JSGarbageCollect(context.jsGlobalContextRef)
                continuation.resume()
            }
        }
    }
}

struct StepRow: Identifiable {
    let id = UUID()
    var name: String
    var ms: Double?
    var ok: Bool?
    var detail: String
    var footprintAfter: UInt64?
    var peakDuring: UInt64?
}

@MainActor
@Observable
final class LanguageServiceBench {
    enum Mode: String, CaseIterable, Identifiable {
        case disk
        case memory

        var id: String { rawValue }
        var title: String { self == .disk ? "磁盘（Swift 宿主）" : "内存（同 jsc-driver.js）" }
    }

    var noteCount = 1000
    var mode: Mode = .disk
    var running = false
    var status = "未运行"
    var rows: [StepRow] = []
    var memory: [(label: String, value: String)] = []
    var finishedAt: Date?
    var lastRunDescription = ""
    @ObservationIgnored private var lastRunFile = "language-service-results.md"

    /// 实验 03 README 里 Linux 上 JavaScriptCore 关闭 JIT 的数字（1,000 篇，x86 服务器），对照用
    static let reference: [(String, String)] = [
        ("首次索引 + 标题搜索", "429 ms"),
        ("路径补全", "26.1 ms"),
        ("标题锚点补全", "0.8 ms"),
        ("大纲", "0.2 ms"),
        ("断链检查", "5.4 ms"),
        ("移动文件后的引用修改", "604 ms"),
    ]

    func run() async {
        guard !running else { return }
        running = true
        rows = []
        memory = []
        finishedAt = nil
        let n = noteCount
        let mode = self.mode
        lastRunDescription = "\(n) 篇笔记，\(mode.title)"
        lastRunFile = "language-service-\(mode.rawValue)-\(n).md"
        defer {
            running = false
            finishedAt = Date()
            writeResults()
        }
        do {
            guard let script = Bundle.main.url(forResource: "mdls", withExtension: "js"),
                  let generator = Bundle.main.url(forResource: "make-workspace", withExtension: "js") else {
                throw BenchError.failed("App 包里缺少 mdls.js 或 make-workspace.js")
            }
            let service: BenchLanguageService
            var baseline: UInt64 = 0
            switch mode {
            case .disk:
                let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appending(path: "bench-workspace", directoryHint: .isDirectory)
                status = "正在生成工作区…"
                let start = now()
                try await Task.detached { try WorkspaceGenerator.make(noteCount: n, at: root) }.value
                rows.append(StepRow(name: "生成工作区（写 \(n + 22) 个文件）", ms: now() - start, ok: true, detail: ""))
                baseline = MemoryProbe.footprint
                status = "正在载入 mdls.js…"
                let sampler = PeakSampler()
                sampler.start()
                let loadStart = now()
                service = try await Task.detached { try DiskLanguageService(root: root, script: script) }.value
                let loadMs = now() - loadStart
                rows.append(StepRow(name: "载入脚本（1.2 MB）并初始化", ms: loadMs, ok: true, detail: "",
                                    footprintAfter: MemoryProbe.footprint, peakDuring: sampler.stop()))
            case .memory:
                baseline = MemoryProbe.footprint
                status = "正在生成内存工作区并载入 mdls.js…"
                let sampler = PeakSampler()
                sampler.start()
                let inMemory = try await Task.detached {
                    try InMemoryLanguageService(noteCount: n, generator: generator, script: script)
                }.value
                let peak = sampler.stop()
                rows.append(StepRow(name: "生成工作区（JavaScript 内存）", ms: inMemory.generationMs, ok: true, detail: ""))
                rows.append(StepRow(name: "载入脚本（1.2 MB）并初始化", ms: inMemory.scriptMs, ok: true, detail: "",
                                    footprintAfter: MemoryProbe.footprint, peakDuring: peak))
                service = inMemory
            }
            memory.append(("开始前（工作区已生成）", Format.mb(baseline)))
            try await runSteps(service, noteCount: n, baseline: baseline)
            status = "完成"
        } catch {
            status = "出错：\(error.localizedDescription)"
        }
    }

    private func runSteps(_ service: BenchLanguageService, noteCount n: Int, baseline: UInt64) async throws {
        let scratch = service.uri("scratch.md")
        let pathLine = "路径补全：[a](./notes/"
        let anchorLine = "锚点补全：[b](#"

        try await step("首次索引 + 标题搜索", service) {
            try await service.call("workspaceSymbols", params: ["query": "小节"])
        } check: { value in
            let count = (value as? [Any])?.count ?? 0
            return (count >= n, "\(count) 个标题")
        }
        afterIndex = MemoryProbe.footprint

        // 位置按 UTF-16 计数，与 LSP 和 JavaScript 字符串一致
        try await step("路径补全", service) {
            try await service.call("completions", params: ["uri": scratch, "line": 2, "character": pathLine.utf16.count])
        } check: { value in
            let labels = (value as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
            let ok = labels.contains("note-0.md") && labels.contains { $0.contains("中文") }
            return (ok, "\(labels.count) 项，含 note-0.md 与中文文件名：\(ok ? "是" : "否")")
        }
        try await step("路径补全（再一次）", service) {
            try await service.call("completions", params: ["uri": scratch, "line": 2, "character": pathLine.utf16.count])
        } check: { value in
            let count = (value as? [Any])?.count ?? 0
            return (count > 0, "\(count) 项")
        }
        try await step("标题锚点补全", service) {
            try await service.call("completions", params: ["uri": scratch, "line": 4, "character": anchorLine.utf16.count])
        } check: { value in
            let labels = (value as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
            let ok = labels.contains { $0.range(of: "scratch", options: .caseInsensitive) != nil }
            return (ok, "\(labels.count) 项")
        }
        try await step("大纲", service) {
            try await service.call("outline", params: ["uri": service.uri("notes/note-0.md")])
        } check: { value in
            let first = (value as? [[String: Any]])?.first
            let name = first?["name"] as? String ?? "?"
            let children = (first?["children"] as? [Any])?.count ?? 0
            return (name == "# 笔记 0" && children == 2, "首项「\(name)」，\(children) 个子项")
        }
        try await step("断链检查", service) {
            try await service.call("diagnostics", params: ["uri": scratch])
        } check: { value in
            let codes = (value as? [[String: Any]] ?? []).compactMap { $0["code"] as? String }
            return (codes.contains("link.no-such-file"), codes.joined(separator: "、"))
        }
        try await step("移动文件后的引用修改", service) {
            try await service.move("notes/note-3.md", to: "archive/note-3.md")
        } check: { value in
            let changes = (value as? [String: Any])?["changes"] as? [[String: Any]] ?? []
            let edits = changes.flatMap { $0["edits"] as? [[String: Any]] ?? [] }
            let pointsToArchive = edits.contains { ($0["newText"] as? String)?.contains("archive/note-3.md") == true }
            return (!edits.isEmpty && pointsToArchive, "\(changes.count) 个文件里的 \(edits.count) 处修改")
        }

        let beforeGC = MemoryProbe.footprint
        await service.collectGarbage()
        let afterGC = MemoryProbe.footprint
        let snapshot = MemoryProbe.snapshot()
        memory.append(("首次索引之后", Format.mb(afterIndex)))
        memory.append(("全部步骤之后", Format.mb(beforeGC)))
        memory.append(("垃圾回收之后", Format.mb(afterGC)))
        memory.append(("比开始前多", Format.signedMB(Int64(afterGC) - Int64(baseline))))
        memory.append(("各步骤期间的最高值", Format.mb(rows.compactMap(\.peakDuring).max() ?? 0)))
        memory.append(("进程有史以来的峰值", Format.mb(snapshot.lifetimePeak)))
        memory.append(("离系统内存上限还有", snapshot.available > 0 ? Format.mb(snapshot.available) : "—（模拟器没有上限）"))
    }

    @ObservationIgnored private var afterIndex: UInt64 = 0

    private func step(_ name: String, _ service: BenchLanguageService,
                      _ work: () async throws -> (json: Data, ms: Double),
                      check: (Any) -> (Bool, String)) async throws {
        status = "\(name)…"
        let sampler = PeakSampler()
        sampler.start()
        let result: (json: Data, ms: Double)
        do {
            result = try await work()
        } catch {
            _ = sampler.stop()
            rows.append(StepRow(name: name, ms: nil, ok: false, detail: error.localizedDescription))
            throw error
        }
        let peak = sampler.stop()
        // 先记内存再在 Swift 里解析结果，解析用的内存不算进这一步
        let after = MemoryProbe.footprint
        let value = (try? JSONSerialization.jsonObject(with: result.json, options: [.fragmentsAllowed])) ?? NSNull()
        let (ok, detail) = check(value)
        rows.append(StepRow(name: name, ms: result.ms, ok: ok, detail: detail,
                            footprintAfter: after, peakDuring: max(peak, after)))
    }

    // MARK: - 结果

    func reportText() -> String {
        var out: [String] = []
        out.append("# 链接语言服务（实验 03）复核结果")
        out.append("")
        out.append("时间：\((finishedAt ?? Date()).formatted(date: .numeric, time: .standard))")
        out.append("设备：\(DeviceInfo.summary)")
        out.append("工作区：\(lastRunDescription)")
        out.append("")
        out.append("| 步骤 | 耗时 | 检查 | 步骤后内存 | 步骤中最高 |")
        out.append("| --- | ---: | --- | ---: | ---: |")
        for row in rows {
            let check = row.ok.map { $0 ? "通过" : "不通过" } ?? ""
            out.append("| \(row.name) | \(Format.ms(row.ms)) | \(check)\(row.detail.isEmpty ? "" : "：\(row.detail)") | "
                + "\(row.footprintAfter.map(Format.mb) ?? "") | \(row.peakDuring.map(Format.mb) ?? "") |")
        }
        out.append("")
        out.append("内存是 App 进程的 phys_footprint：")
        out.append("")
        for item in memory { out.append("- \(item.label)：\(item.value)") }
        out.append("")
        out.append("状态：\(status)")
        return out.joined(separator: "\n") + "\n"
    }

    func writeResults() {
        ResultStore.write(reportText(), name: lastRunFile)
    }
}
