// 判断某个环境里 JavaScript 的 JIT 是否开着：同一份基准（Resources/jit-probe.js）在几个环境里各跑两遍取快的，
// 与「肯定没有 JIT」的对照组比。对照组有两个：
// - 关闭 JIT 的网页：WKWebpagePreferences.securityRestrictionMode = .maximizeCompatibility（iOS 26.4 起），
//   头文件写明 “JavaScript JIT compilation disabled (interpreter-only execution)”；
// - App 内的 JSContext：真机上第三方 App 没有 JIT 权限（模拟器跑在 Mac 上，可能有 JIT）。
import JavaScriptCore
import UIKit
import WebKit

struct ProbeResult {
    var kernels: [(name: String, ms: Double)]
    var total: Double

    static func decode(_ json: String) throws -> ProbeResult {
        guard let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let total = object["total"] as? Double,
              let kernels = object["kernels"] as? [[Any]] else { throw ProbeError.badResult(json) }
        return ProbeResult(kernels: kernels.compactMap { pair in
            guard pair.count == 2, let name = pair[0] as? String, let ms = pair[1] as? Double else { return nil }
            return (name, ms)
        }, total: total)
    }

    /// 两次里取总耗时短的那次，减少偶然的干扰
    static func best(_ results: [ProbeResult]) -> ProbeResult? {
        results.min { $0.total < $1.total }
    }
}

enum ProbeError: LocalizedError {
    case missingScript, badResult(String), timeout(String), loadFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingScript: return "App 包里没有 jit-probe.js"
        case let .badResult(text): return "基准结果无法解析：\(text.prefix(200))"
        case let .timeout(what): return "等待超时：\(what)"
        case let .loadFailed(what): return "载入失败：\(what)"
        }
    }
}

enum JITProbe {
    static let source: String = {
        guard let url = Bundle.main.url(forResource: "jit-probe", withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }()

    /// 在已经载入好的网页里跑。evaluateJavaScript 不受页面内容安全策略的限制（预览页禁止了 eval）。
    @MainActor
    static func run(in webView: WKWebView, repeats: Int = 2) async throws -> ProbeResult {
        guard !source.isEmpty else { throw ProbeError.missingScript }
        var results: [ProbeResult] = []
        for _ in 0..<repeats {
            let value = try await webView.evaluateJavaScript(source + "\n;JITProbe.run(1);", contentWorld: .page)
            guard let json = value as? String else { throw ProbeError.badResult(String(describing: value)) }
            results.append(try ProbeResult.decode(json))
        }
        return ProbeResult.best(results)!
    }

    /// 在 App 进程内的 JSContext 里跑（后台线程）。
    static func runInJSContext(repeats: Int = 2) async throws -> ProbeResult {
        guard !source.isEmpty else { throw ProbeError.missingScript }
        return try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                let context = JSContext(virtualMachine: JSVirtualMachine())!
                let nativeNow: @convention(block) () -> Double = { CACurrentMediaTime() * 1000 }
                context.setObject(nativeNow, forKeyedSubscript: "__nativeNow" as NSString)
                context.evaluateScript(source)
                var results: [ProbeResult] = []
                for _ in 0..<repeats {
                    guard let json = context.evaluateScript("JITProbe.run(1)")?.toString(),
                          let result = try? ProbeResult.decode(json) else {
                        continuation.resume(throwing: ProbeError.badResult(context.exception?.toString() ?? "JSContext"))
                        return
                    }
                    results.append(result)
                }
                continuation.resume(returning: ProbeResult.best(results)!)
            }
            thread.stackSize = 4 << 20
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }
}

/// 临时的网页环境：按给定配置建一个 WKWebView，放进界面（保持前台优先级，否则 WebKit 可能降低它的进程优先级），
/// 载入之后跑基准，用完移除。
@MainActor
final class ProbeWebView: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private var finished = false
    private var failure: Error?

    init(configuration: WKWebViewConfiguration) {
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.isInspectable = true
    }

    func attach(to container: UIView) {
        webView.frame = container.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(webView)
    }

    func detach() {
        webView.removeFromSuperview()
    }

    func load(_ url: URL) async throws {
        finished = false
        failure = nil
        webView.load(URLRequest(url: url))
        try await waitUntilLoaded(what: url.absoluteString)
    }

    /// 不联网，把给定的 HTML 当作这个地址的响应。用来得到 https / http 来源的页面。
    func loadSimulated(_ url: URL, html: String) async throws {
        finished = false
        failure = nil
        webView.loadSimulatedRequest(URLRequest(url: url), responseHTML: html)
        try await waitUntilLoaded(what: url.absoluteString)
    }

    private func waitUntilLoaded(what: String, timeout: Double = 30_000) async throws {
        let start = now()
        while !finished {
            if let failure { throw ProbeError.loadFailed("\(what)：\(failure.localizedDescription)") }
            if now() - start > timeout { throw ProbeError.timeout(what) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failure = error
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failure = error
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failure = ProbeError.loadFailed("网页进程被终止")
    }
}
