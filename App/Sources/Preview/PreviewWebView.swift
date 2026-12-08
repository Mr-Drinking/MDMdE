// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 真实 GFM 预览视图（ADR-003 / ADR-013）：
//   · 复用实验 02 构建的 markdown-it + MathJax + Mermaid + highlight.js + DOMPurify 前端产物；
//   · 通过自定义协议 mdmde-preview://app/ 供应预览资源，并通过 mdmde-preview://app/ws/<docBase>/
//     直接读取磁盘工作区里的相对图片与音视频（支持 HTTP 206 Range 分段请求）；
//   · 保留中文不做斜体（font-synthesis-style: none）、自动深色与 OLED 纯黑切换、滚动同步与网页进程终止恢复；
//   · 提供「复制为富文本（HTML）」与「导出 HTML / PDF」能力（ADR-007）。

import Foundation
import SwiftUI
import UniformTypeIdentifiers
@preconcurrency import WebKit

// MARK: - 自定义协议处理器（支持工作区媒体 Range 206）

@MainActor
final class PreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "mdmde-preview"
    static let origin = "mdmde-preview://app/"

    let distRoot: URL
    var documentDirectoryURL: URL?

    private var active: [ObjectIdentifier: PreviewCancelFlag] = [:]
    private let ioQueue = DispatchQueue(label: "mdmde.preview.scheme.io", qos: .userInitiated)
    nonisolated private static let chunkSize = 512 * 1024

    override init() {
        guard let dist = Bundle.main.url(forResource: "dist", withExtension: nil) else {
            fatalError("App 包缺少 dist 预览资源目录")
        }
        self.distRoot = dist
        super.init()
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        let flag = PreviewCancelFlag()
        active[id] = flag

        guard let url = task.request.url, let file = resolve(url) else {
            finishError(task, id: id, status: 404, url: task.request.url)
            return
        }
        let rangeHeader = task.request.value(forHTTPHeaderField: "Range")
        let mime = Self.mimeType(for: file.pathExtension)

        let boxedTask = SendableSchemeTask(task: task)
        ioQueue.async { [weak self] in
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value
            guard let size else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.finishError(boxedTask.task, id: id, status: 404, url: url)
                    }
                }
                return
            }

            let parsedRange = PreviewByteRange.parse(rangeHeader, size: size)
            var status = 200
            var startOffset: Int64 = 0
            var length = size
            var headers = [
                "Content-Type": mime,
                "Accept-Ranges": "bytes",
                "Cache-Control": "no-cache",
            ]
            switch parsedRange {
            case .none:
                break
            case .unsatisfiable:
                headers["Content-Range"] = "bytes */\(size)"
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.finishError(boxedTask.task, id: id, status: 416, url: url, headers: headers)
                    }
                }
                return
            case .bytes(let first, let last):
                status = 206
                startOffset = first
                length = last - first + 1
                headers["Content-Range"] = "bytes \(first)-\(last)/\(size)"
            }
            headers["Content-Length"] = String(length)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!

            var alive = DispatchQueue.main.sync {
                MainActor.assumeIsolated { () -> Bool in
                    guard self?.active[id] != nil else { return false }
                    boxedTask.task.didReceive(response)
                    return true
                }
            }

            if alive, let handle = try? FileHandle(forReadingFrom: file) {
                defer { try? handle.close() }
                try? handle.seek(toOffset: UInt64(startOffset))
                var remaining = length
                while remaining > 0, alive, !flag.isSet {
                    let count = Int(min(remaining, Int64(Self.chunkSize)))
                    guard let chunk = try? handle.read(upToCount: count), !chunk.isEmpty else { break }
                    remaining -= Int64(chunk.count)
                    alive = DispatchQueue.main.sync {
                        MainActor.assumeIsolated { () -> Bool in
                            guard self?.active[id] != nil else { return false }
                            boxedTask.task.didReceive(chunk)
                            return true
                        }
                    }
                }
            }

            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.active.removeValue(forKey: id) != nil {
                        boxedTask.task.didFinish()
                    }
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        active.removeValue(forKey: ObjectIdentifier(task))?.set()
    }

    private func finishError(_ task: WKURLSchemeTask, id: ObjectIdentifier, status: Int, url: URL?, headers: [String: String] = [:]) {
        guard active.removeValue(forKey: id) != nil else { return }
        let target = url ?? URL(string: Self.origin)!
        var fields = headers
        fields["Content-Length"] = "0"
        task.didReceive(HTTPURLResponse(url: target, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!)
        task.didFinish()
    }

    private func resolve(_ url: URL) -> URL? {
        guard url.scheme == Self.scheme, url.host() == "app" else { return nil }
        let rawPath = url.path(percentEncoded: false)
        let parts = rawPath.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return nil }

        // `/doc/...` 映射到当前文稿所在目录（允许 `..` 访问同工作区上级目录的资源）
        if parts[0] == "doc", let baseDir = documentDirectoryURL {
            let rel = parts.dropFirst().joined(separator: "/")
            return baseDir.appending(path: rel).standardizedFileURL
        }
        guard !parts.contains(".."), !parts.contains(".") else { return nil }
        return distRoot.appending(path: parts.joined(separator: "/"))
    }

    private static let knownTypes: [String: String] = [
        "html": "text/html; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "svg": "image/svg+xml",
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "gif": "image/gif",
        "webp": "image/webp",
        "woff2": "font/woff2",
        "mp4": "video/mp4",
        "m4v": "video/x-m4v",
        "mov": "video/quicktime",
        "mp3": "audio/mpeg",
        "m4a": "audio/mp4",
    ]

    private static func mimeType(for ext: String) -> String {
        let low = ext.lowercased()
        if let known = knownTypes[low] { return known }
        return UTType(filenameExtension: low)?.preferredMIMEType ?? "application/octet-stream"
    }
}

private nonisolated final class PreviewCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

private struct SendableSchemeTask: @unchecked Sendable {
    let task: WKURLSchemeTask
}

private nonisolated enum PreviewByteRange: Sendable {
    case none
    case unsatisfiable
    case bytes(Int64, Int64)

    static func parse(_ header: String?, size: Int64) -> PreviewByteRange {
        guard let header, header.hasPrefix("bytes=") else { return .none }
        let spec = header.dropFirst("bytes=".count).trimmingCharacters(in: .whitespaces)
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { return .none }
        let left = spec[..<dash].trimmingCharacters(in: .whitespaces)
        let right = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        guard size > 0 else { return .unsatisfiable }
        if left.isEmpty {
            guard let suffix = Int64(right), suffix > 0 else { return .unsatisfiable }
            return .bytes(max(0, size - suffix), size - 1)
        }
        guard let first = Int64(left), first < size else { return .unsatisfiable }
        if right.isEmpty { return .bytes(first, size - 1) }
        guard let last = Int64(right), last >= first else { return .unsatisfiable }
        return .bytes(first, min(last, size - 1))
    }
}

// MARK: - SwiftUI 预览视图（接管渲染、滚动同步、进程终止恢复与链接跳转）

struct GFMPreviewWebView: UIViewRepresentable {
    let markdown: String
    let revision: Int
    let documentDirectoryURL: URL?
    let initialLine: Double
    let syncTargetLine: Double?
    let bodyFontSize: CGFloat
    let topContentInset: CGFloat
    let bottomContentInset: CGFloat
    let scrollIndicatorTopInset: CGFloat
    let scrollIndicatorBottomInset: CGFloat
    let usesOLEDBlack: Bool
    let theme: AppTheme
    let onOpenLink: (String) -> Void
    let onScrollToLine: ((Double) -> Void)?
    var onScrollChromeUpdate: ((_ deltaY: CGFloat, _ isAtTop: Bool) -> Void)?
    var onRegisterSnapshotProvider: ((@escaping () -> UIImage?) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let handler = PreviewSchemeHandler()
        handler.documentDirectoryURL = documentDirectoryURL
        context.coordinator.schemeHandler = handler

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(handler, forURLScheme: PreviewSchemeHandler.scheme)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.ignoresViewportScaleLimits = false
        config.userContentController.add(WeakPreviewMessageHandler(target: context.coordinator), name: "preview")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        let bg = EditorPreferences.previewBackgroundColor(usesOLEDBlack: usesOLEDBlack)
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.topEdgeEffect.style = .soft
        webView.scrollView.verticalScrollIndicatorInsets = UIEdgeInsets(
            top: max(0, scrollIndicatorTopInset),
            left: 0,
            bottom: max(0, scrollIndicatorBottomInset),
            right: 0
        )
        // 禁止整页双指/双击缩放，避免与边缘侧滑返回、Mermaid 局部横滚及行号同步冲突
        webView.scrollView.bouncesZoom = false
        webView.scrollView.minimumZoomScale = 1.0
        webView.scrollView.maximumZoomScale = 1.0
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.overrideUserInterfaceStyle = theme.uiStyle
        context.coordinator.webView = webView
        let coord = context.coordinator
        onRegisterSnapshotProvider? { [weak coord] in
            coord?.captureWebViewSnapshot()
        }
        context.coordinator.loadPreviewShell()
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        coord.schemeHandler?.documentDirectoryURL = documentDirectoryURL
        webView.overrideUserInterfaceStyle = theme.uiStyle
        onRegisterSnapshotProvider? { [weak coord] in
            coord?.captureWebViewSnapshot()
        }

        let bg = EditorPreferences.previewBackgroundColor(usesOLEDBlack: usesOLEDBlack)
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        let indTop = max(0, scrollIndicatorTopInset)
        let indBottom = max(0, scrollIndicatorBottomInset)
        if abs(webView.scrollView.verticalScrollIndicatorInsets.top - indTop) > 0.5
            || abs(webView.scrollView.verticalScrollIndicatorInsets.bottom - indBottom) > 0.5
        {
            webView.scrollView.verticalScrollIndicatorInsets = UIEdgeInsets(top: indTop, left: 0, bottom: indBottom, right: 0)
        }
        coord.updateIfNeeded(
            markdown: markdown,
            revision: revision,
            bodyFontSize: bodyFontSize,
            topInset: topContentInset,
            bottomInset: bottomContentInset,
            usesOLEDBlack: usesOLEDBlack,
            syncLine: syncTargetLine
        )
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "preview")
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: GFMPreviewWebView
        weak var webView: WKWebView?
        var schemeHandler: PreviewSchemeHandler?

        private var isPageReady = false
        private var lastRenderedRevision: Int = -1
        private var lastRenderedMarkdown: String = ""
        private var lastOLED: Bool?
        private var lastFontSize: CGFloat?
        private var lastTopInset: CGFloat?
        private var lastBottomInset: CGFloat?
        private var lastReportedTopLine: Double = 0
        private var lastSyncedLine: Double?

        init(_ parent: GFMPreviewWebView) {
            self.parent = parent
            self.lastReportedTopLine = parent.initialLine
        }

        func loadPreviewShell() {
            isPageReady = false
            lastRenderedRevision = -1
            lastOLED = nil
            lastFontSize = nil
            lastTopInset = nil
            lastBottomInset = nil
            let url = URL(string: "\(PreviewSchemeHandler.origin)index.html")!
            webView?.load(URLRequest(url: url))
        }

        func captureWebViewSnapshot() -> UIImage? {
            guard let webView,
                  webView.window != nil,
                  !webView.isHidden,
                  webView.bounds.width > 40,
                  webView.bounds.height > 40
            else { return nil }
            let wasHidden = webView.scrollView.topEdgeEffect.isHidden
            webView.scrollView.topEdgeEffect.isHidden = true
            defer { webView.scrollView.topEdgeEffect.isHidden = wasHidden }
            let format = UIGraphicsImageRendererFormat()
            format.scale = min(max(webView.traitCollection.displayScale, 1.0), 2.0)
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(bounds: webView.bounds, format: format)
            return renderer.image { _ in
                webView.drawHierarchy(in: webView.bounds, afterScreenUpdates: !wasHidden)
            }
        }

        func updateIfNeeded(
            markdown: String,
            revision: Int,
            bodyFontSize: CGFloat,
            topInset: CGFloat,
            bottomInset: CGFloat,
            usesOLEDBlack: Bool,
            syncLine: Double?
        ) {
            guard isPageReady, let webView else { return }

            if lastOLED != usesOLEDBlack {
                lastOLED = usesOLEDBlack
                webView.evaluateJavaScript("MDPreview.setOLED(\(usesOLEDBlack ? "true" : "false")); 0")
            }

            if lastFontSize == nil || abs((lastFontSize ?? 0) - bodyFontSize) > 0.25 {
                lastFontSize = bodyFontSize
                webView.evaluateJavaScript("MDPreview.setFontSize(\(bodyFontSize)); 0")
            }

            if lastTopInset == nil
                || abs((lastTopInset ?? 0) - topInset) > 0.5
                || abs((lastBottomInset ?? 0) - bottomInset) > 0.5
            {
                lastTopInset = topInset
                lastBottomInset = bottomInset
                webView.evaluateJavaScript("MDPreview.setContentInsets(\(topInset), \(bottomInset), \(topInset)); 0")
            }

            if lastRenderedRevision != revision || lastRenderedMarkdown != markdown {
                let firstRender = (lastRenderedRevision == -1)
                lastRenderedRevision = revision
                lastRenderedMarkdown = markdown
                let targetLine = firstRender ? parent.initialLine : nil
                renderMarkdown(markdown, line: targetLine)
            } else if let syncLine, abs((lastSyncedLine ?? -999) - syncLine) > 0.08 {
                lastSyncedLine = syncLine
                webView.evaluateJavaScript("MDPreview.scrollToLine(\(syncLine)); 0")
            }
        }

        private func renderMarkdown(_ markdown: String, line: Double?) {
            guard let webView else { return }
            var options: [String: Any] = [:]
            if let line { options["line"] = line }
            Task { @MainActor in
                _ = try? await webView.callAsyncJavaScript(
                    "await MDPreview.render(markdown, options); return 0;",
                    arguments: ["markdown": markdown, "options": options],
                    contentWorld: .page
                )
            }
        }

        // MARK: WKScriptMessageHandler

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let dict = message.body as? [String: Any], let type = dict["type"] as? String else { return }
            switch type {
            case "ready":
                isPageReady = true
                // 设置相对路径基址指向当前文稿目录，图片与音视频自动经自定义协议加载
                webView?.evaluateJavaScript("MDPreview.setBase('\(PreviewSchemeHandler.origin)doc/'); 0")
                updateIfNeeded(
                    markdown: parent.markdown,
                    revision: parent.revision,
                    bodyFontSize: parent.bodyFontSize,
                    topInset: parent.topContentInset,
                    bottomInset: parent.bottomContentInset,
                    usesOLEDBlack: parent.usesOLEDBlack,
                    syncLine: parent.syncTargetLine
                )
            case "scroll":
                if let line = (dict["line"] as? NSNumber)?.doubleValue {
                    lastReportedTopLine = line
                    parent.onScrollToLine?(line)
                }
                let deltaY = CGFloat((dict["deltaY"] as? NSNumber)?.doubleValue ?? 0)
                let isAtTop = (dict["isAtTop"] as? NSNumber)?.boolValue ?? false
                parent.onScrollChromeUpdate?(deltaY, isAtTop)
            case "link":
                if let href = dict["href"] as? String {
                    parent.onOpenLink(href)
                }
            default:
                break
            }
        }

        // MARK: 网页进程被系统终止后的恢复（按源码行号恢复，ADR-003）

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            lastRenderedRevision = -1
            let resumeLine = lastReportedTopLine
            isPageReady = false
            let url = URL(string: "\(PreviewSchemeHandler.origin)index.html")!
            webView.load(URLRequest(url: url))
            lastSyncedLine = resumeLine
        }
    }
}

private final class WeakPreviewMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - 导出 HTML / 富文本剪贴板辅助（复用预览管线，ADR-007）

@MainActor
final class PreviewExportHelper: NSObject, WKScriptMessageHandler {
    private var webView: WKWebView?
    private var schemeHandler: PreviewSchemeHandler?
    private var readyContinuation: CheckedContinuation<Void, Never>?

    func renderHTMLFragment(for markdown: String) async -> String? {
        let wv = await ensureLoadedWebView()
        let result = try? await wv.callAsyncJavaScript(
            "return MDPreview.toRichTextHtml(markdown);",
            arguments: ["markdown": markdown],
            contentWorld: .page
        )
        return result as? String
    }

    private func ensureLoadedWebView() async -> WKWebView {
        if let webView { return webView }
        let handler = PreviewSchemeHandler()
        schemeHandler = handler
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(handler, forURLScheme: PreviewSchemeHandler.scheme)
        config.userContentController.add(WeakPreviewMessageHandler(target: self), name: "preview")
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 800), configuration: config)
        webView = wv
        await withCheckedContinuation { cont in
            readyContinuation = cont
            wv.load(URLRequest(url: URL(string: "\(PreviewSchemeHandler.origin)index.html")!))
        }
        return wv
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any], dict["type"] as? String == "ready" else { return }
        readyContinuation?.resume()
        readyContinuation = nil
    }
}
