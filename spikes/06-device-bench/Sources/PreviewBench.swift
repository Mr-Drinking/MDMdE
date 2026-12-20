// 预览管线（实验 02）的真机复核：dist/ 经自定义协议载入 WKWebView，然后
// 1. 渲染计时：生成 HTML 与 Mermaid 的耗时，默认配置和关闭 JIT 的对照配置各一遍；
// 2. JIT 判断：同一份小基准在几个环境里比耗时（JITProbe.swift）；
// 3. 视频：现场生成的视频经自定义协议播放，自动拖动，记录每个分段请求；
// 4. 网页进程终止：在 webViewWebContentProcessDidTerminate 里重新载入，按终止前的源码行号恢复滚动位置；
// 5. 中文不做斜体（ADR-013）：同一元素斜体与正体各截一张图，逐像素比较。
import SwiftUI
import WebKit

enum PreviewSample: String, CaseIterable, Identifiable {
    case kitchenSink
    case long

    var id: String { rawValue }

    var title: String {
        switch self {
        case .kitchenSink: return "全特性样例"
        case .long: return "10 万字长文"
        }
    }

    var fileName: String {
        switch self {
        case .kitchenSink: return "gfm-kitchen-sink.md"
        case .long: return "long-100k.md"
        }
    }

    func text(in samplesRoot: URL) throws -> String {
        try String(contentsOf: samplesRoot.appending(path: fileName), encoding: .utf8)
    }
}

struct RenderStats {
    var htmlMs: Double
    var mermaidMs: Double
    var diagrams: Int
    var chars: Int
    /// 原生端看到的往返时间：传入文档、渲染、Mermaid、排版到下一帧、结果传回
    var wallMs: Double
}

struct RenderRecord: Identifiable {
    let id = UUID()
    var sample: String
    var configuration: String
    var pageReadyMs: Double?
    var cold: RenderStats
    var warm: [RenderStats]
}

struct JITRow: Identifiable {
    let id = UUID()
    var environment: String
    var result: ProbeResult?
    var error: String?
}

struct ItalicsRow: Identifiable {
    let id = UUID()
    var label: String
    /// 斜体与正体的截图是否逐像素相同
    var identical: Bool
    var expectedIdentical: Bool
    var passed: Bool { identical == expectedIdentical }
}

struct SeekResult: Identifiable {
    let id = UUID()
    var target: Double
    var actual: Double
    var ms: Double
    var readyState: Int
}

struct VideoState {
    var status = "未生成（首次运行时现场生成，约 30 MB）"
    var fileSize: Int64 = 0
    var generationMs: Double?
    var metadataMs: Double?
    var duration: Double?
    var seeks: [SeekResult] = []
    var played: String = ""
    var requests = 0
    var rangeRequests = 0
    var statuses: [Int: Int] = [:]
    var stopped = 0
    var bytes: Int64 = 0
    var recent: [String] = []
    var verdict = ""

    mutating func resetRequests() {
        requests = 0
        rangeRequests = 0
        statuses = [:]
        stopped = 0
        bytes = 0
        recent = []
    }
}

struct TerminationRecord: Identifiable {
    let id = UUID()
    var reason: String
    var lineBefore: Double
    var lineAfter: Double?
    /// 从开始恢复到页面重新渲染完
    var recoveryMs: Double?
    /// 从开始恢复到滚动位置真正到位
    var settledMs: Double?
    var settle: SettleResult?
    var hogMB: Double?
    var error: String?
}

/// 程序滚动之后，滚动位置多久真正到位。iOS 上 WKWebView 的程序滚动是异步生效的：
/// 界面进程可能先把旧位置推回来（回跳），过一会儿才落到新位置。
struct SettleResult {
    var line: Double
    /// 到位并稳定下来的时刻（从发出滚动算起）；没到位时是 nil
    var arrivedMs: Double?
    /// 到位之后又离开的次数
    var reverts: Int
    /// 等了一半时间仍没到位，补滚了一次
    var rescrolled: Bool
}

struct ScrollSyncReport {
    var jumps: [(target: Double, settle: SettleResult)] = []
    /// 页面能滚到的最远处（最后一屏的顶部行号）
    var maxLine: Double = 0
    var followStride: Double = 0
    var followFinal: Double = 0
    var follow: SettleResult?
    var followMaxDeviation: Double = 0
    /// 连续跟随结束后，页面回传给原生端的滚动消息数（真实 App 里它们会反过来带动编辑器）
    var strayMessages = 0
}

enum BenchError: LocalizedError {
    case timeout(String)
    case badResult(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case let .timeout(what): return "等待超时：\(what)"
        case let .badResult(what): return "结果无法解析：\(what)"
        case let .failed(what): return what
        }
    }
}

@MainActor
@Observable
final class PreviewBench: NSObject {
    // MARK: 界面上显示的状态

    var status = "正在载入预览页…"
    var busy = false
    /// 当前预览页是否用关闭 JIT 的配置（对照组）
    private(set) var jitDisabled = false
    /// 页面回传的顶部源码行号（带小数）。网页进程被终止后据此恢复滚动位置。
    var lastTopLine: Double = 0
    var pageReadyMs: Double?
    var requestCount = 0
    var renders: [RenderRecord] = []
    var jitRows: [JITRow] = []
    var jitVerdict = ""
    var italics: [ItalicsRow] = []
    var italicsNote = ""
    var video = VideoState()
    var terminations: [TerminationRecord] = []
    var scrollSync: ScrollSyncReport?
    var hogMB: Double = 0
    var errors: [String] = []
    var finishedAt: Date?

    /// 预览页和临时的对照网页都放在这个视图里
    let container = UIView()

    // MARK: 内部状态

    @ObservationIgnored let schemeHandler = BundleSchemeHandler()
    @ObservationIgnored private(set) var webView: WKWebView!
    @ObservationIgnored private var pageReady = false
    /// 每次载入预览页加一，写进地址的查询串；只认当前这次载入的「就绪」消息
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var loadStarted: Double = 0
    @ObservationIgnored private var currentMarkdown = ""
    @ObservationIgnored private var recovering = false
    @ObservationIgnored private var hogFinished: String?
    @ObservationIgnored private var scrollMessages = 0

    override init() {
        super.init()
        container.backgroundColor = .systemBackground
        schemeHandler.onRequest = { [weak self] record in self?.didServe(record) }
        rebuildWebView()
    }

    var configurationName: String { jitDisabled ? "关闭 JIT（对照）" : "默认配置" }

    // MARK: - 网页视图

    func makeConfiguration(jitDisabled: Bool) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: BundleSchemeHandler.scheme)
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        if jitDisabled {
            // iOS 26.4 起。头文件：JavaScript JIT compilation disabled (interpreter-only execution)
            configuration.defaultWebpagePreferences.securityRestrictionMode = .maximizeCompatibility
        }
        return configuration
    }

    func setJITDisabled(_ disabled: Bool) {
        guard disabled != jitDisabled else { return }
        jitDisabled = disabled
        rebuildWebView()
    }

    func rebuildWebView() {
        if let old = webView {
            old.navigationDelegate = nil
            old.configuration.userContentController.removeScriptMessageHandler(forName: "preview")
            old.removeFromSuperview()
        }
        let configuration = makeConfiguration(jitDisabled: jitDisabled)
        configuration.userContentController.add(WeakScriptHandler(target: self), name: "preview")
        let view = WKWebView(frame: container.bounds, configuration: configuration)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.navigationDelegate = self
        view.isInspectable = true
        // 截图的坐标与网页视口一致，不让系统按安全区域加内边距
        view.scrollView.contentInsetAdjustmentBehavior = .never
        container.insertSubview(view, at: 0)
        webView = view
        loadPage()
    }

    private func loadPage() {
        pageReady = false
        loadGeneration += 1
        loadStarted = now()
        status = "正在载入预览页…"
        webView.load(URLRequest(url: BundleSchemeHandler.url("index.html?load=\(loadGeneration)")))
    }

    private func waitForReady(timeout: Double = 30_000) async throws {
        let start = now()
        while !pageReady {
            if now() - start > timeout { throw BenchError.timeout("预览页就绪") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// 重新载入预览页，等页面报告就绪；相对路径的图片、视频按 samples/ 目录解析。返回就绪耗时。
    @discardableResult
    func freshPage() async throws -> Double {
        loadPage()
        try await waitForReady()
        _ = try await webView.evaluateJavaScript("MDPreview.setBase('\(BundleSchemeHandler.origin)samples/'); 0",
                                                 contentWorld: .page)
        return pageReadyMs ?? 0
    }

    func render(_ markdown: String, line: Double? = nil) async throws -> RenderStats {
        currentMarkdown = markdown
        var options: [String: Any] = [:]
        if let line { options["line"] = line }
        let start = now()
        let value = try await webView.callAsyncJavaScript("""
            const stats = await MDPreview.render(markdown, options);
            await new Promise((resolve) => requestAnimationFrame(() => setTimeout(resolve, 0)));
            return JSON.stringify(stats);
            """, arguments: ["markdown": markdown, "options": options], contentWorld: .page)
        let wall = now() - start
        guard let json = value as? String,
              let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw BenchError.badResult("render 返回 \(String(describing: value))")
        }
        return RenderStats(htmlMs: (object["htmlMs"] as? NSNumber)?.doubleValue ?? 0,
                           mermaidMs: (object["mermaidMs"] as? NSNumber)?.doubleValue ?? 0,
                           diagrams: (object["diagrams"] as? NSNumber)?.intValue ?? 0,
                           chars: (object["chars"] as? NSNumber)?.intValue ?? 0,
                           wallMs: wall)
    }

    func topLine() async throws -> Double {
        let value = try await webView.evaluateJavaScript("MDPreview.topLine()", contentWorld: .page)
        return (value as? NSNumber)?.doubleValue ?? 0
    }

    // MARK: - 全部运行

    func runAll() async {
        guard !busy else { return }
        busy = true
        renders.removeAll()
        jitRows.removeAll()
        jitVerdict = ""
        italics.removeAll()
        scrollSync = nil
        terminations.removeAll()
        errors.removeAll()
        finishedAt = nil

        setJITDisabled(false)
        await attempt("渲染（默认配置）") {
            try await self.benchmark(.kitchenSink)
            try await self.benchmark(.long)
        }
        await attempt("JIT 判断") { try await self.runJITProbe() }
        setJITDisabled(true)
        await attempt("渲染（关闭 JIT）") {
            try await self.benchmark(.kitchenSink)
            try await self.benchmark(.long)
        }
        setJITDisabled(false)
        await attempt("中文斜体") { try await self.checkItalics() }
        await attempt("视频") { try await self.runVideoTest() }
        await attempt("滚动同步") { try await self.runScrollSyncTest() }
        await attempt("模拟终止") { try await self.simulateTermination() }
        // 模拟器跑在 Mac 上，网页进程没有内存上限，耗尽内存的办法终止不了它；只在真机上做
        if !DeviceInfo.isSimulator || UserDefaults.standard.bool(forKey: "realTerminationOnSimulator") {
            await attempt("真的终止") { try await self.realTermination() }
        }
        finishedAt = Date()
        status = errors.isEmpty ? "全部完成" : "完成，但有 \(errors.count) 项出错"
        busy = false
        writeResults()
    }

    /// 单项操作的外壳：忙碌标记、出错记录、写结果文件
    func runSingle(_ name: String, _ body: @escaping () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        let errorCount = errors.count
        await attempt(name, body)
        if errors.count == errorCount { status = "\(name)：完成" }
        busy = false
        writeResults()
    }

    private func attempt(_ name: String, _ body: () async throws -> Void) async {
        do {
            try await body()
        } catch {
            errors.append("\(name)：\(error.localizedDescription)")
            status = "\(name)出错：\(error.localizedDescription)"
        }
    }

    // MARK: - 渲染计时

    func benchmark(_ sample: PreviewSample, warmRuns: Int = 3) async throws {
        status = "\(sample.title)（\(configurationName)）：载入预览页…"
        let ready = try await freshPage()
        let text = try sample.text(in: schemeHandler.samplesRoot)
        status = "\(sample.title)（\(configurationName)）：首次渲染…"
        let cold = try await render(text)
        var warm: [RenderStats] = []
        for run in 0..<warmRuns {
            status = "\(sample.title)（\(configurationName)）：第 \(run + 2) 次渲染…"
            warm.append(try await render(text))
        }
        renders.append(RenderRecord(sample: sample.title, configuration: configurationName,
                                    pageReadyMs: ready, cold: cold, warm: warm))
    }

    func show(_ sample: PreviewSample) async throws {
        try await freshPage()
        _ = try await render(try sample.text(in: schemeHandler.samplesRoot))
    }

    // MARK: - JIT 判断

    func runJITProbe() async throws {
        var rows: [JITRow] = []
        jitRows = []
        jitVerdict = "正在判断…"

        func add(_ environment: String, _ work: () async throws -> ProbeResult) async {
            status = "JIT 判断：\(environment)…"
            do {
                rows.append(JITRow(environment: environment, result: try await work()))
            } catch {
                rows.append(JITRow(environment: environment, error: error.localizedDescription))
            }
            jitRows = rows
        }

        if !pageReady { try await freshPage() }
        await add("预览页本身（自定义协议，\(configurationName)）") {
            try await JITProbe.run(in: self.webView)
        }
        await add("自定义协议 + 关闭 JIT（对照组）") {
            let probe = ProbeWebView(configuration: self.makeConfiguration(jitDisabled: true))
            probe.attach(to: self.container)
            defer { probe.detach() }
            try await probe.load(BundleSchemeHandler.url("index.html"))
            return try await JITProbe.run(in: probe.webView)
        }
        let blank = "<!doctype html><meta charset=\"utf-8\"><title>JIT 判断</title><p>JIT 判断</p>"
        await add("模拟的 https 页面") {
            let probe = ProbeWebView(configuration: WKWebViewConfiguration())
            probe.attach(to: self.container)
            defer { probe.detach() }
            try await probe.loadSimulated(URL(string: "https://jit-probe.invalid/")!, html: blank)
            return try await JITProbe.run(in: probe.webView)
        }
        await add("模拟的 http 页面") {
            let probe = ProbeWebView(configuration: WKWebViewConfiguration())
            probe.attach(to: self.container)
            defer { probe.detach() }
            try await probe.loadSimulated(URL(string: "http://jit-probe.invalid/")!, html: blank)
            return try await JITProbe.run(in: probe.webView)
        }
        await add("App 内的 JSContext") {
            try await JITProbe.runInJSContext()
        }
        jitVerdict = Self.verdict(rows)
    }

    /// 与「自定义协议 + 关闭 JIT」的对照组比总耗时：不到一半算开着，超过四分之三算关着。
    static func verdict(_ rows: [JITRow]) -> String {
        guard rows.count >= 2, let reference = rows[1].result?.total, reference > 0 else {
            return "缺少对照组的数据，无法判断"
        }
        func judge(_ total: Double) -> String {
            let ratio = total / reference
            let percent = Int((ratio * 100).rounded())
            if ratio < 0.5 { return "JIT 开着（耗时是对照组的 \(percent)%）" }
            if ratio > 0.75 { return "JIT 关着（耗时是对照组的 \(percent)%）" }
            return "无法判断（耗时是对照组的 \(percent)%）"
        }
        var lines: [String] = []
        for (index, row) in rows.enumerated() where index != 1 {
            if let total = row.result?.total { lines.append("\(row.environment)：\(judge(total))") }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 中文不做斜体

    func checkItalics() async throws {
        status = "中文斜体：渲染样例…"
        try await freshPage()
        _ = try await render("*中文强调* 与 *English emphasis*，还有 <i>斜体标签</i>、<cite>引用标题</cite>。\n")
        _ = try await webView.evaluateJavaScript("window.scrollTo(0, 0); 0", contentWorld: .page)
        let synthesis = try await webView.evaluateJavaScript(
            "getComputedStyle(document.querySelector('#content em')).fontSynthesisStyle || '（不支持这个属性）'",
            contentWorld: .page) as? String ?? "?"
        let cases: [(label: String, selector: String, index: Int, expectIdentical: Bool)] = [
            ("*中文强调*：汉字", "#content em", 0, true),
            ("*English emphasis*：西文", "#content em", 1, false),
            ("<i> 里的汉字", "#content i", 0, true),
            ("<cite> 里的汉字", "#content cite", 0, true),
        ]
        var rows: [ItalicsRow] = []
        for item in cases {
            status = "中文斜体：\(item.label)…"
            let identical = try await italicSnapshotsIdentical(selector: item.selector, index: item.index)
            rows.append(ItalicsRow(label: item.label, identical: identical, expectedIdentical: item.expectIdentical))
        }
        italics = rows
        italicsNote = "font-synthesis-style 的计算值：\(synthesis)"
    }

    /// 同一个元素按斜体和正体各截一张图，比较像素是否完全相同。相同说明斜体没有效果（汉字保持直立）。
    private func italicSnapshotsIdentical(selector: String, index: Int) async throws -> Bool {
        let arguments: [String: Any] = ["selector": selector, "index": index]
        let value = try await webView.callAsyncJavaScript("""
            const r = document.querySelectorAll(selector)[index].getBoundingClientRect();
            return [r.left, r.top, r.width, r.height];
            """, arguments: arguments, contentWorld: .page)
        let numbers = (value as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
        guard numbers.count == 4, numbers[2] > 0 else { throw BenchError.badResult("\(selector) 的位置") }
        // 斜体字形会伸出元素的方框，四周多截一点
        let rect = CGRect(x: numbers[0] - 8, y: numbers[1] - 4, width: numbers[2] + 16, height: numbers[3] + 8)
        let italic = try await snapshot(rect)
        _ = try await webView.callAsyncJavaScript("""
            document.querySelectorAll(selector)[index].style.fontStyle = 'normal';
            await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)));
            """, arguments: arguments, contentWorld: .page)
        let upright = try await snapshot(rect)
        _ = try await webView.callAsyncJavaScript("document.querySelectorAll(selector)[index].style.fontStyle = '';",
                                                  arguments: arguments, contentWorld: .page)
        guard let a = Self.pixels(italic), let b = Self.pixels(upright) else { throw BenchError.failed("截图失败") }
        return a == b
    }

    private func snapshot(_ rect: CGRect) async throws -> UIImage {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        configuration.afterScreenUpdates = true
        return try await webView.takeSnapshot(configuration: configuration)
    }

    private static func pixels(_ image: UIImage) -> Data? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        var data = Data(count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? data : nil
    }

    // MARK: - 视频与分段请求

    static let videoMarkdown = """
        # 视频拖动测试

        测试视频由 App 现场生成：30 秒、1280×720、H.264，索引在文件尾部（与相机拍的文件一样）。
        经自定义协议 `mdpreview:` 提供，播放器要用分段请求（Range）取数据。

        <video controls playsinline preload="metadata" src="../media/\(TestVideoMaker.fileName)"></video>

        拖动进度条：画面中央的秒数应与进度条的位置一致，橙色进度条应与秒数对应。
        """

    func showVideoPage() async throws {
        try await ensureVideo()
        try await freshPage()
        _ = try await render(Self.videoMarkdown)
    }

    private func ensureVideo() async throws {
        if TestVideoMaker.exists {
            video.fileSize = TestVideoMaker.fileSize
            video.status = "已生成"
            return
        }
        video.status = "正在生成测试视频…"
        status = "正在生成测试视频（只在第一次）…"
        let start = now()
        try await TestVideoMaker.make { [weak self] progress in
            Task { @MainActor in
                self?.video.status = "正在生成测试视频… \(Int(progress * 100))%"
            }
        }
        video.generationMs = now() - start
        video.fileSize = TestVideoMaker.fileSize
        video.status = "已生成"
    }

    func runVideoTest() async throws {
        try await ensureVideo()
        try await freshPage()
        video.resetRequests()
        video.seeks = []
        video.verdict = ""
        video.played = ""
        _ = try await render(Self.videoMarkdown)
        status = "视频：等元数据，然后自动拖动…"
        let value = try await webView.callAsyncJavaScript(Self.seekScript, arguments: [:], contentWorld: .page)
        guard let json = value as? String,
              let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw BenchError.badResult("拖动测试返回 \(String(describing: value))")
        }
        if let message = object["error"] as? String { throw BenchError.failed("视频：\(message)") }
        video.duration = (object["duration"] as? NSNumber)?.doubleValue
        video.metadataMs = (object["metadataMs"] as? NSNumber)?.doubleValue
        video.seeks = (object["seeks"] as? [[String: Any]] ?? []).map { item in
            SeekResult(target: (item["target"] as? NSNumber)?.doubleValue ?? 0,
                       actual: (item["actual"] as? NSNumber)?.doubleValue ?? 0,
                       ms: (item["ms"] as? NSNumber)?.doubleValue ?? 0,
                       readyState: (item["readyState"] as? NSNumber)?.intValue ?? 0)
        }
        if let played = object["played"] as? [String: Any] {
            if let error = played["error"] as? String {
                video.played = "播放失败：\(error)"
            } else {
                let from = (played["from"] as? NSNumber)?.doubleValue ?? 0
                let to = (played["to"] as? NSNumber)?.doubleValue ?? 0
                video.played = String(format: "从 %.2f 秒播放约 1.2 秒，停在 %.2f 秒", from, to)
            }
        }
        // 等最后几个请求收尾，计数才完整
        try await Task.sleep(for: .milliseconds(500))
        let seeksOK = !video.seeks.isEmpty && video.seeks.allSatisfy { abs($0.actual - $0.target) < 0.25 && $0.readyState >= 2 }
        let partial = video.statuses[206, default: 0]
        video.verdict = seeksOK && partial > 0
            ? "拖动正常：\(video.seeks.count) 次全部落在目标位置，播放器发了 \(video.rangeRequests) 个分段请求（206 共 \(partial) 个）"
            : "有问题：拖动结果或分段请求不符合预期，见下面的明细"
    }

    /// 在页面里自动拖动：等元数据，跳到几个位置并等 seeked，最后静音播放约 1 秒确认能接着播。
    static let seekScript = """
        const v = document.querySelector('video');
        if (!v) return JSON.stringify({ error: '页面里没有 video 元素' });
        const wait = (events, ms) => new Promise((resolve, reject) => {
          const timer = setTimeout(() => { cleanup(); reject(new Error('等待 ' + events.join('/') + ' 超时')); }, ms);
          const handlers = events.map((name) => { const h = () => { cleanup(); resolve(name); }; v.addEventListener(name, h); return [name, h]; });
          const onError = () => { cleanup(); reject(new Error('播放器报错：' + (v.error ? v.error.code + ' ' + v.error.message : '未知'))); };
          v.addEventListener('error', onError);
          function cleanup() { clearTimeout(timer); handlers.forEach(([n, h]) => v.removeEventListener(n, h)); v.removeEventListener('error', onError); }
        });
        try {
          const t0 = performance.now();
          if (v.readyState < 1) await wait(['loadedmetadata'], 30000);
          const metadataMs = Math.round(performance.now() - t0);
          const seeks = [];
          for (const target of [20, 5, 27.5, 12.25, 1]) {
            const s0 = performance.now();
            v.currentTime = target;
            await wait(['seeked'], 30000);
            if (v.readyState < 2) { try { await wait(['loadeddata', 'canplay'], 5000); } catch (e) {} }
            seeks.push({ target, actual: v.currentTime, ms: Math.round(performance.now() - s0), readyState: v.readyState });
          }
          let played;
          try {
            v.muted = true;
            const from = v.currentTime;
            await v.play();
            await new Promise((r) => setTimeout(r, 1200));
            v.pause();
            played = { from, to: v.currentTime };
          } catch (e) { played = { error: String(e) }; }
          return JSON.stringify({ duration: v.duration, metadataMs, seeks, played });
        } catch (e) {
          return JSON.stringify({ error: String(e && e.message || e) });
        }
        """

    private func didServe(_ record: BundleSchemeHandler.Record) {
        requestCount += 1
        guard record.path.hasPrefix("/media/") else { return }
        video.requests += 1
        if record.range != nil { video.rangeRequests += 1 }
        video.statuses[record.status, default: 0] += 1
        if record.stopped { video.stopped += 1 }
        video.bytes += record.bytes
        let line = "\(record.range ?? "无 Range") → \(record.status)\(record.stopped ? "，中途叫停" : "")，"
            + "送出 \(Format.bytes(record.bytes))，\(Format.ms(record.milliseconds))"
        video.recent.insert(line, at: 0)
        if video.recent.count > 12 { video.recent.removeLast() }
    }

    // MARK: - 网页进程终止与恢复

    /// 长文渲染并滚到中间，返回页面回传的顶部行号。
    private func prepareForTermination() async throws -> Double {
        try await freshPage()
        _ = try await render(try PreviewSample.long.text(in: schemeHandler.samplesRoot), line: 1500.5)
        try await Task.sleep(for: .milliseconds(300))
        // 程序滚动之后 200 毫秒内页面不回传位置（防止来回同步）；再像用户那样滚一个像素，让页面回传
        _ = try await webView.evaluateJavaScript("window.scrollBy(0, 1); 0", contentWorld: .page)
        try await Task.sleep(for: .milliseconds(300))
        return lastTopLine
    }

    // MARK: - 滚动位置何时到位

    /// 在页面里每 16 毫秒看一次顶部行号，直到它离目标不到半行、并稳定三次。
    /// scroll 为真时先发出 scrollToLine；rescrollAfter 毫秒后仍没到位就再滚一次（真实 App 可以这样兜底）。
    static let settleScript = """
        const t0 = performance.now();
        if (scroll) MDPreview.scrollToLine(line);
        let stable = 0, reverts = 0, there = false, arrived = null, rescrolled = false;
        while (performance.now() - t0 < timeout) {
          const near = Math.abs(MDPreview.topLine() - line) < 0.5;
          if (near) {
            if (!there) arrived = performance.now() - t0;
            there = true;
            if (++stable >= 3) break;
          } else {
            if (there) reverts++;
            there = false; stable = 0; arrived = null;
          }
          if (rescrollAfter > 0 && !rescrolled && performance.now() - t0 > rescrollAfter) { MDPreview.scrollToLine(line); rescrolled = true; }
          await new Promise((r) => setTimeout(r, 16));
        }
        return JSON.stringify({ line: MDPreview.topLine(), arrived: stable >= 3 ? arrived : null, reverts, rescrolled });
        """

    func settle(at line: Double, scroll: Bool, timeout: Double = 3000, rescrollAfter: Double = 0) async throws -> SettleResult {
        let value = try await webView.callAsyncJavaScript(Self.settleScript, arguments: [
            "line": line, "scroll": scroll, "timeout": timeout, "rescrollAfter": rescrollAfter,
        ], contentWorld: .page)
        guard let json = value as? String,
              let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw BenchError.badResult("滚动位置")
        }
        return SettleResult(line: (object["line"] as? NSNumber)?.doubleValue ?? 0,
                            arrivedMs: (object["arrived"] as? NSNumber)?.doubleValue,
                            reverts: (object["reverts"] as? NSNumber)?.intValue ?? 0,
                            rescrolled: object["rescrolled"] as? Bool ?? false)
    }

    // MARK: - 滚动同步（编辑器驱动预览）

    /// 1. 单次跳转（「打开时同步一次」）：五次，间隔 0.6 秒，量到位用时和回跳次数。
    /// 2. 连续跟随（「进度一直绑定」）：每 16 毫秒发一次 scrollToLine，共 60 次，从第 100 行滚到第 1280 行，
    ///    然后量最终到位用时、途中最大偏差，以及结束后页面回传了几条滚动消息（会反过来带动编辑器）。
    /// 滚到页面最底下，返回那时的顶部行号
    private func settleAtBottom() async throws -> Double {
        _ = try await webView.evaluateJavaScript("window.scrollTo(0, document.documentElement.scrollHeight); 0", contentWorld: .page)
        try await Task.sleep(for: .milliseconds(500))
        return try await topLine()
    }

    func runScrollSyncTest() async throws {
        status = "滚动同步：准备长文…"
        try await freshPage()
        _ = try await render(try PreviewSample.long.text(in: schemeHandler.samplesRoot))
        try await Task.sleep(for: .milliseconds(800))
        var report = ScrollSyncReport()
        // 目标行按页面能滚到的最远处折算：视口越高，最后一屏的顶部行号越小
        let bottom = try await settleAtBottom()
        report.maxLine = bottom
        let targets = [0.25, 0.85, 0.5, 0.95, 0.03].map { (($0 * bottom) * 4).rounded() / 4 + 0.25 }
        for target in targets {
            status = "滚动同步：跳到第 \(target) 行…"
            report.jumps.append((target, try await settle(at: target, scroll: true)))
            scrollSync = report
            try await Task.sleep(for: .milliseconds(600))
        }
        status = "滚动同步：连续跟随…"
        let before = scrollMessages
        // 从最远处的 5% 滚到 80%，每步的行数随文档长短变化
        let first = (bottom * 0.05).rounded()
        let stride = ((bottom * 0.8 - first) / 59).rounded()
        let value = try await webView.callAsyncJavaScript("""
            let maxDeviation = 0;
            for (let i = 0; i < 60; i++) {
              const line = first + i * stride;
              MDPreview.scrollToLine(line);
              await new Promise((r) => setTimeout(r, 16));
              maxDeviation = Math.max(maxDeviation, Math.abs(MDPreview.topLine() - line));
            }
            return maxDeviation;
            """, arguments: ["first": first, "stride": stride], contentWorld: .page)
        report.followMaxDeviation = (value as? NSNumber)?.doubleValue ?? 0
        report.followStride = stride
        report.followFinal = first + 59 * stride
        report.follow = try await settle(at: report.followFinal, scroll: false)
        try await Task.sleep(for: .milliseconds(1000))
        report.strayMessages = scrollMessages - before
        scrollSync = report
    }

    /// 不终止进程，只把页面清空，然后走与真正终止时相同的恢复流程。
    func simulateTermination() async throws {
        status = "模拟终止：准备长文…"
        let before = try await prepareForTermination()
        status = "模拟终止：清空页面后恢复…"
        webView.load(URLRequest(url: URL(string: "about:blank")!))
        try await Task.sleep(for: .milliseconds(300))
        await recover(reason: "模拟（只清空页面，进程没被终止）", lineBefore: before, hogMB: nil)
    }

    /// 让预览页不断申请内存，直到系统终止网页进程；恢复由 webViewWebContentProcessDidTerminate 触发。
    func realTermination() async throws {
        status = "真的终止：准备长文…"
        _ = try await prepareForTermination()
        let countBefore = terminations.count
        hogMB = 0
        hogFinished = nil
        status = "真的终止：网页进程正在耗尽内存…"
        let cap = DeviceInfo.isSimulator ? 1024 : 0
        _ = try? await webView.evaluateJavaScript(Self.hogScript(capMB: cap), contentWorld: .page)
        let start = now()
        while terminations.count == countBefore {
            if let finished = hogFinished {
                throw BenchError.failed("分配了 \(Int(hogMB)) MB，网页进程仍未被终止（\(finished)）")
            }
            if now() - start > 180_000 { throw BenchError.timeout("网页进程被终止（已分配 \(Int(hogMB)) MB）") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// 每轮申请 4 块 64 MB 并逐页写入（只申请不写入，内存不会真正占用），然后让出主线程、回传进度。
    static func hogScript(capMB: Int) -> String {
        """
        (function () {
          if (window.__hogRunning) return 0;
          window.__hogRunning = true;
          window.__hog = [];
          const capMB = \(capMB);
          const post = (m) => { try { webkit.messageHandlers.preview.postMessage(m); } catch (e) {} };
          let total = 0, chunk = 64, failures = 0;
          function step() {
            for (let k = 0; k < 4; k++) {
              try {
                const bytes = chunk * 1048576;
                const a = new Uint8Array(bytes);
                for (let i = 0; i < bytes; i += 4096) a[i] = 1;
                window.__hog.push(a);
                total += chunk;
                failures = 0;
              } catch (e) {
                failures++;
                if (chunk > 1) chunk = Math.max(1, chunk >> 1);
                if (failures > 50) { post({ type: 'hog', mb: total, done: '申请内存一直失败：' + e }); return; }
              }
              if (capMB && total >= capMB) {
                window.__hog = null; window.__hogRunning = false;
                post({ type: 'hog', mb: total, done: '到了模拟器上设的 ' + capMB + ' MB 上限，已释放' });
                return;
              }
            }
            post({ type: 'hog', mb: total });
            setTimeout(step, 0);
          }
          step();
          return 0;
        })();
        """
    }

    private func recover(reason: String, lineBefore: Double, hogMB: Double?) async {
        guard !recovering else { return }
        recovering = true
        defer { recovering = false }
        let start = now()
        var record = TerminationRecord(reason: reason, lineBefore: lineBefore, hogMB: hogMB)
        status = "\(reason)：正在恢复…"
        do {
            try await freshPage()
            if !currentMarkdown.isEmpty { _ = try await render(currentMarkdown, line: lineBefore) }
            record.recoveryMs = now() - start
            // 渲染时已经按行号滚过；新载入的页面里这次滚动可能被界面进程盖掉，等它真正到位，1.5 秒还没到就补滚一次
            let settled = try await settle(at: lineBefore, scroll: false, timeout: 4000, rescrollAfter: 1500)
            record.settle = settled
            record.settledMs = settled.arrivedMs.map { (record.recoveryMs ?? 0) + $0 }
            record.lineAfter = settled.line
            status = "\(reason)：已恢复"
        } catch {
            record.error = error.localizedDescription
            status = "\(reason)：恢复失败"
        }
        terminations.append(record)
        self.hogMB = 0
        writeResults()
    }

    // MARK: - 结果

    func reportText() -> String {
        var out: [String] = []
        out.append("# 预览管线（实验 02）复核结果")
        out.append("")
        out.append("时间：\((finishedAt ?? Date()).formatted(date: .numeric, time: .standard))")
        out.append("设备：\(DeviceInfo.summary)")
        out.append("")
        out.append("## 渲染耗时")
        out.append("")
        out.append("| 样例 | 配置 | 页面就绪 | 首次：HTML | 首次：Mermaid | 之后：HTML 中位数 | 之后：Mermaid 中位数 | 首次端到端 | 之后端到端中位数 |")
        out.append("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
        for r in renders {
            out.append("| \(r.sample) | \(r.configuration) | \(Format.ms(r.pageReadyMs)) | \(Format.ms(r.cold.htmlMs)) | "
                + "\(r.cold.diagrams > 0 ? Format.ms(r.cold.mermaidMs) : "—") | \(Format.ms(Format.median(r.warm.map(\.htmlMs)))) | "
                + "\(r.cold.diagrams > 0 ? Format.ms(Format.median(r.warm.map(\.mermaidMs))) : "—") | "
                + "\(Format.ms(r.cold.wallMs)) | \(Format.ms(Format.median(r.warm.map(\.wallMs)))) |")
        }
        out.append("")
        out.append("首次 Mermaid 含载入 mermaid.min.js（5.6 MB）；端到端是原生端看到的往返时间，含排版到下一帧。")
        out.append("")
        out.append("## JIT 判断")
        out.append("")
        out.append("| 环境 | 合计 | 各项 |")
        out.append("| --- | ---: | --- |")
        for row in jitRows {
            if let result = row.result {
                let detail = result.kernels.map { "\($0.name) \(Format.ms($0.ms))" }.joined(separator: "，")
                out.append("| \(row.environment) | \(Format.ms(result.total)) | \(detail) |")
            } else {
                out.append("| \(row.environment) | — | 出错：\(row.error ?? "") |")
            }
        }
        out.append("")
        out.append(jitVerdict.isEmpty ? "（未运行）" : jitVerdict)
        out.append("")
        out.append("## 中文不做斜体")
        out.append("")
        for row in italics {
            out.append("- \(row.label)：斜体与正体截图\(row.identical ? "相同（没有变斜）" : "不同（变斜了）")，"
                + "\(row.passed ? "符合预期" : "不符合预期")")
        }
        if !italicsNote.isEmpty { out.append("- \(italicsNote)") }
        out.append("")
        out.append("## 视频与分段请求")
        out.append("")
        out.append("- 文件：\(Format.mb(UInt64(video.fileSize)))\(video.generationMs.map { "，生成用时 \(Format.ms($0))" } ?? "")")
        if let duration = video.duration { out.append(String(format: "- 时长 %.2f 秒，取得元数据 %@", duration, Format.ms(video.metadataMs))) }
        for seek in video.seeks {
            out.append(String(format: "- 拖到 %.2f 秒：落在 %.2f 秒，用时 %@，readyState %d", seek.target, seek.actual,
                              Format.ms(seek.ms), seek.readyState))
        }
        if !video.played.isEmpty { out.append("- \(video.played)") }
        let statuses = video.statuses.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: "，")
        out.append("- 视频请求 \(video.requests) 个，带 Range 的 \(video.rangeRequests) 个，状态 \(statuses)，"
            + "中途叫停 \(video.stopped) 个，共送出 \(Format.mb(UInt64(video.bytes)))")
        for line in video.recent.reversed() { out.append("  - \(line)") }
        if !video.verdict.isEmpty { out.append("- 结论：\(video.verdict)") }
        out.append("")
        out.append("## 滚动同步（编辑器驱动预览）")
        out.append("")
        if let sync = scrollSync {
            for jump in sync.jumps {
                out.append("- 跳到第 \(String(format: "%.2f", jump.target)) 行：\(Self.describe(jump.settle))")
            }
            out.append(String(format: "- 页面能滚到的最远处：顶部第 %.1f 行（跳转目标按它折算）", sync.maxLine))
            if let follow = sync.follow {
                out.append("- 连续跟随（每 16 毫秒滚 \(Int(sync.followStride)) 行，共 60 次）：途中最大偏差 \(String(format: "%.1f", sync.followMaxDeviation)) 行；"
                    + "最后一次（第 \(Int(sync.followFinal)) 行）\(Self.describe(follow))；结束后页面回传滚动消息 \(sync.strayMessages) 条")
            }
        } else {
            out.append("（未运行）")
        }
        out.append("")
        out.append("## 网页进程终止后的恢复")
        out.append("")
        for t in terminations { out.append("- " + Self.describe(t)) }
        if terminations.isEmpty { out.append("（未运行）") }
        if !errors.isEmpty {
            out.append("")
            out.append("## 出错")
            out.append("")
            for error in errors { out.append("- \(error)") }
        }
        return out.joined(separator: "\n") + "\n"
    }

    func writeResults() {
        ResultStore.write(reportText(), name: "preview-results.md")
    }

    static func describe(_ settle: SettleResult) -> String {
        var parts: [String] = []
        if let ms = settle.arrivedMs {
            parts.append("\(Format.ms(ms)) 到位")
        } else {
            parts.append(String(format: "没有到位（停在第 %.2f 行）", settle.line))
        }
        if settle.reverts > 0 { parts.append("中途回跳 \(settle.reverts) 次") }
        if settle.rescrolled { parts.append("补滚了一次") }
        return parts.joined(separator: "，")
    }

    static func describe(_ t: TerminationRecord) -> String {
        var line = "\(t.reason)：终止前顶部第 \(String(format: "%.2f", t.lineBefore)) 行"
        if let ms = t.recoveryMs { line += "，\(Format.ms(ms)) 重新渲染完" }
        if let ms = t.settledMs { line += "，\(Format.ms(ms)) 滚动位置到位" }
        if let settle = t.settle {
            line += String(format: "（第 %.2f 行", settle.line)
            if settle.reverts > 0 { line += "，中途回跳 \(settle.reverts) 次" }
            if settle.rescrolled { line += "，补滚了一次" }
            line += "）"
        }
        if let mb = t.hogMB { line += "，终止前网页进程已申请约 \(Int(mb)) MB" }
        if let error = t.error { line += "，出错：\(error)" }
        return line
    }
}

// MARK: - 网页回调

extension PreviewBench: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === webView,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        switch type {
        case "ready":
            // 被顶替的旧载入如果还是发出了「就绪」，不算
            guard message.frameInfo.request.url?.query == "load=\(loadGeneration)" else { return }
            pageReady = true
            pageReadyMs = now() - loadStarted
            status = "预览页已就绪（\(Format.ms(pageReadyMs))）"
        case "scroll":
            scrollMessages += 1
            if let line = (body["line"] as? NSNumber)?.doubleValue { lastTopLine = line }
        case "hog":
            hogMB = (body["mb"] as? NSNumber)?.doubleValue ?? hogMB
            if let done = body["done"] as? String { hogFinished = done }
        default:
            break
        }
    }
}

extension PreviewBench: WKNavigationDelegate {
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        let line = lastTopLine
        let allocated = hogMB > 0 ? hogMB : nil
        Task { await self.recover(reason: "网页进程被终止", lineBefore: line, hogMB: allocated) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        reportLoadFailure(webView, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        reportLoadFailure(webView, error)
    }

    /// 新的载入顶替了还没完成的旧载入时，旧的会以「已取消」失败，这不算出错。
    private func reportLoadFailure(_ webView: WKWebView, _ error: Error) {
        guard webView === self.webView else { return }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        errors.append("页面载入失败：\(error.localizedDescription)")
    }
}

/// WKUserContentController 会强引用消息处理者；中间隔一层弱引用，避免循环引用。
@MainActor
final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
