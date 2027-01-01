// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 真实 GFM 预览视图（ADR-003 / ADR-013）：
//   · 双 Scheme 来源隔离：外壳静态资源走 mdmde-preview://app/，工作区图片/音视频走独立 mdmde-asset://ws/；
//   · 严格路径边界与符号链接校验 + 媒体扩展名白名单 + sandbox CSP，杜绝越权读取与同源脚本注入；
//   · 默认 CSP 屏蔽远程图片/媒体加载，放行哪些按设置里选的那一档（RemoteMediaPolicy）；
//   · 导航全拦截（仅放行外壳 index.html）、WKContentWorld.defaultClient 桥接隔离、WKUIDelegate 禁预取；
//   · 同一篇同一时刻只画一遍，画完取最新的；网页进程没了自动重新载入，接连没了两次就停下（PreviewCrashLimit）；
//   · 直接行号滚动通道，避免长文主线程比对字符串。

import Foundation
import MarkdownCore
import SwiftUI
import UniformTypeIdentifiers
@preconcurrency import WebKit

// MARK: - 静态外壳协议处理器（mdmde-preview://app/）

@MainActor
final class PreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "mdmde-preview"
    static let origin = "mdmde-preview://app/"
    static let remoteMediaQueryName = "remote"

    private let resolvedDistRoot: URL?
    var remoteMedia = RemoteMediaPolicy.blocked
    private var active: [ObjectIdentifier: PreviewCancelFlag] = [:]
    private let ioQueue = DispatchQueue(label: "mdmde.preview.scheme.io", qos: .userInitiated)

    override init() {
        let dist = Bundle.main.url(forResource: "dist", withExtension: nil)
        self.resolvedDistRoot = dist?.resolvingSymlinksInPath().standardizedFileURL
        super.init()
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        let flag = PreviewCancelFlag()
        active[id] = flag

        guard let url = task.request.url, let file = resolve(url) else {
            PreviewSchemeSupport.finishError(task, id: id, status: 404, url: task.request.url, fallbackOrigin: Self.origin, active: &active)
            return
        }

        // index.html 只在请求带的放行标记和宿主此刻的一致时才放宽 img-src / media-src
        if file.lastPathComponent == "index.html",
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        {
            let requested = components.queryItems?.first(where: { $0.name == Self.remoteMediaQueryName })?.value
            let policy = requested == remoteMedia.rawValue ? remoteMedia : .blocked
            serveIndexHTML(file: file, url: url, policy: policy, task: task, id: id)
            return
        }

        PreviewSchemeSupport.serveLocalFile(
            file,
            for: task,
            id: id,
            url: url,
            rangeHeader: task.request.value(forHTTPHeaderField: "Range"),
            extraHeaders: [:],
            active: &active,
            ioQueue: ioQueue,
            onComplete: { [weak self] in
                self?.active.removeValue(forKey: id)
            }
        )
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        active.removeValue(forKey: ObjectIdentifier(task))?.set()
    }

    private func serveIndexHTML(file: URL, url: URL, policy: RemoteMediaPolicy, task: WKURLSchemeTask, id: ObjectIdentifier) {
        let boxedTask = SendableSchemeTask(task: task)
        ioQueue.async { [weak self] in
            guard var html = try? String(contentsOf: file, encoding: .utf8) else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        PreviewSchemeSupport.finishError(boxedTask.task, id: id, status: 404, url: url, fallbackOrigin: Self.origin, active: &self.active)
                    }
                }
                return
            }
            // 响应头和页面里的 meta 同时生效，取两者都放行的：放宽时两处一起换
            let csp = policy.contentSecurityPolicy
            html = html.replacingOccurrences(of: RemoteMediaPolicy.blocked.contentSecurityPolicy, with: csp)
            let data = Data(html.utf8)
            let headers = [
                "Content-Type": "text/html; charset=utf-8",
                "Content-Length": String(data.count),
                "Cache-Control": "no-cache",
                "Content-Security-Policy": csp,
            ]
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.active.removeValue(forKey: id) != nil else { return }
                    boxedTask.task.didReceive(response)
                    boxedTask.task.didReceive(data)
                    boxedTask.task.didFinish()
                }
            }
        }
    }

    private func resolve(_ url: URL) -> URL? {
        guard let resolvedDistRoot, url.scheme == Self.scheme, url.host() == "app" else { return nil }
        let rawPath = url.path(percentEncoded: false)
        let parts = WorkspacePath.components(of: rawPath).map(String.init)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else { return nil }
        guard WorkspaceStore.hasExactCasePath(relativeComponents: parts, under: resolvedDistRoot) else { return nil }
        let candidate = resolvedDistRoot.appending(path: parts.joined(separator: "/")).resolvingSymlinksInPath().standardizedFileURL
        guard PreviewSchemeSupport.isPath(candidate, insideRoot: resolvedDistRoot) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        return candidate
    }
}

// MARK: - 独立工作区媒体协议处理器（mdmde-asset://ws/，带根目录与白名单校验）

@MainActor
final class WorkspaceAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "mdmde-asset"
    static let origin = "mdmde-asset://ws/"

    nonisolated static let allowedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "bmp", "ico", "svg", "tif", "tiff",
        "mp4", "m4v", "mov", "webm", "mp3", "m4a", "wav", "ogg", "aac", "flac",
    ]

    var workspaceRootURL: URL?
    var fallbackDocumentDirectoryURL: URL?
    /// 仅 iCloud 工作区或命中 `.icloud` 占位符时才触发云端状态探测与按需下载，避免本地/外部盘媒体多余开销。
    var isICloudWorkspace = false

    /// 网页解析过的地址换回链接：文稿里的按 `<base>` 解析过，从根文件夹算起（`/文/甲.md`）。问不出原样写的时才用，多写的 `../` 已经没有了。
    static func link(fromResolved url: URL) -> String {
        let address = url.absoluteString
        switch url.scheme {
        case scheme:
            let link = "/" + address.dropFirst(origin.count)
            // 页内的 `#节` 解析成了 `/目录/#节`
            guard let hash = link.unicodeScalars.firstIndex(of: "#"), link.unicodeScalars[..<hash].last == "/" else { return link }
            return String(link.unicodeScalars[hash...])
        // 外壳自己的，哪儿也不去
        case PreviewSchemeHandler.scheme, "about": return "#"
        default: return address
        }
    }

    private var active: [ObjectIdentifier: PreviewCancelFlag] = [:]
    private let ioQueue = DispatchQueue(label: "mdmde.preview.asset.io", qos: .userInitiated, attributes: .concurrent)

    func baseURL(for documentDirectoryURL: URL?) -> String {
        guard let root = workspaceRootURL ?? fallbackDocumentDirectoryURL else {
            return Self.origin
        }
        guard let docDir = documentDirectoryURL else { return Self.origin }
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let resolvedDoc = docDir.resolvingSymlinksInPath().standardizedFileURL
        guard PreviewSchemeSupport.isPath(resolvedDoc, insideRoot: resolvedRoot) else {
            return Self.origin
        }
        let canonicalRoot = PreviewSchemeSupport.canonicalPath(of: resolvedRoot)
        let canonicalDoc = PreviewSchemeSupport.canonicalPath(of: resolvedDoc)
        let encoded = WorkspacePath.components(of: canonicalDoc)
            .dropFirst(WorkspacePath.components(of: canonicalRoot).count)
            .compactMap { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) }
            .joined(separator: "/")
        return encoded.isEmpty ? Self.origin : "\(Self.origin)\(encoded)/"
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        let flag = PreviewCancelFlag()
        active[id] = flag

        guard let url = task.request.url, let resolved = resolveAssetLocation(url) else {
            PreviewSchemeSupport.finishError(task, id: id, status: 404, url: task.request.url, fallbackOrigin: Self.origin, active: &active)
            return
        }
        PreviewSchemeSupport.serveLocalFile(
            resolved.fileURL,
            placeholderURL: resolved.placeholderURL,
            canonicalRoot: resolved.canonicalRoot,
            checksICloud: isICloudWorkspace || resolved.placeholderURL != nil,
            for: task,
            id: id,
            url: url,
            rangeHeader: task.request.value(forHTTPHeaderField: "Range"),
            extraHeaders: [
                "Content-Security-Policy": "default-src 'none'; sandbox",
                "X-Content-Type-Options": "nosniff",
            ],
            active: &active,
            ioQueue: ioQueue,
            onComplete: { [weak self] in
                self?.active.removeValue(forKey: id)
            }
        )
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        active.removeValue(forKey: ObjectIdentifier(task))?.set()
    }

    struct ResolvedAsset {
        let fileURL: URL
        let placeholderURL: URL?
        let canonicalRoot: URL
    }

    func resolveAssetLocation(_ url: URL) -> ResolvedAsset? {
        guard url.scheme == Self.scheme, url.host() == "ws" else { return nil }
        guard let root = workspaceRootURL ?? fallbackDocumentDirectoryURL else { return nil }
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        // 先把根目录规范到磁盘真实大小写，防止末段为未下载的 `.icloud` 占位符时 candidate 拿不到 canonicalPathKey 导致前缀比对误拒
        let canonicalRoot = URL(fileURLWithPath: PreviewSchemeSupport.canonicalPath(of: resolvedRoot), isDirectory: true)

        let rawPath = url.path(percentEncoded: false)
        var parts: [String] = []
        for component in WorkspacePath.components(of: rawPath) {
            switch component {
            case ".":
                continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default:
                parts.append(String(component))
            }
        }
        guard !parts.isEmpty else { return nil }

        // 逐段核对磁盘真实文件名大小写（允许末段是精确大小写的 iCloud 未下载占位符）
        guard WorkspaceStore.hasExactCasePath(relativeComponents: parts, under: canonicalRoot, allowICloudPlaceholder: true) else { return nil }

        // 拼接后解析符号链接并标准化，严格校验必须在工作区根目录之内
        let rel = parts.joined(separator: "/")
        let candidate = canonicalRoot.appending(path: rel).resolvingSymlinksInPath().standardizedFileURL
        guard PreviewSchemeSupport.isPath(candidate, insideRoot: canonicalRoot) else { return nil }

        // 仅放行图片与音视频扩展名（拒绝 .html/.js/.plist/.md 等）
        let ext = candidate.pathExtension.lowercased()
        guard Self.allowedExtensions.contains(ext) else { return nil }

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue {
            return ResolvedAsset(fileURL: candidate, placeholderURL: nil, canonicalRoot: canonicalRoot)
        }
        let placeholder = ICloudPlaceholder.placeholderURL(forRealURL: candidate)
        let placeholderValues = try? placeholder.resourceValues(forKeys: [.isSymbolicLinkKey])
        let resolvedPlaceholder = placeholder.resolvingSymlinksInPath().standardizedFileURL
        if placeholderValues?.isSymbolicLink != true,
           PreviewSchemeSupport.isPath(resolvedPlaceholder, insideRoot: canonicalRoot),
           FileManager.default.fileExists(atPath: placeholder.path, isDirectory: &isDir),
           !isDir.boolValue
        {
            return ResolvedAsset(fileURL: candidate, placeholderURL: placeholder, canonicalRoot: canonicalRoot)
        }
        return nil
    }
}

// MARK: - 共享流式响应工具（支持 Range 206）

private enum PreviewSchemeSupport {
    nonisolated private static let chunkSize = 512 * 1024
    /// 云端的图片和视频：几处同时要同一个文件（含一段视频的几个分段请求）只下一次，都不要了才停。
    private static let cloudDownloads = InFlightDownloads<String>()

    static func canonicalPath(of url: URL) -> String {
        (try? url.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? url.path
    }

    static func isPath(_ candidate: URL, insideRoot root: URL) -> Bool {
        PathIdentity.isSameOrDescendant(canonicalPath(of: candidate), of: canonicalPath(of: root))
    }

    @MainActor
    static func finishError(
        _ task: WKURLSchemeTask,
        id: ObjectIdentifier,
        status: Int,
        url: URL?,
        fallbackOrigin: String,
        active: inout [ObjectIdentifier: PreviewCancelFlag]
    ) {
        guard active.removeValue(forKey: id) != nil else { return }
        let target = url ?? URL(string: fallbackOrigin)!
        task.didReceive(HTTPURLResponse(url: target, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "0"])!)
        task.didFinish()
    }

    @MainActor
    static func serveLocalFile(
        _ file: URL,
        placeholderURL: URL? = nil,
        canonicalRoot: URL? = nil,
        checksICloud: Bool = false,
        for task: WKURLSchemeTask,
        id: ObjectIdentifier,
        url: URL,
        rangeHeader: String?,
        extraHeaders: [String: String],
        active: inout [ObjectIdentifier: PreviewCancelFlag],
        ioQueue: DispatchQueue,
        onComplete: @MainActor @escaping () -> Void
    ) {
        guard let flag = active[id] else { return }
        let mime = mimeType(for: file.pathExtension)
        let boxedTask = SendableSchemeTask(task: task)
        let completionBox = SendableMainClosure(onComplete)

        if checksICloud {
            // 把磁盘可用性探测与按需下载全部移出主线程，并按文件路径合并同一媒体的并发 Range 下载请求
            let downloadTask = Task {
                do {
                    let availability = await Task.detached(priority: .userInitiated) {
                        ICloudSyncService.diskAvailability(forLogicalURL: file, placeholderURL: placeholderURL)
                    }.value
                    guard !flag.isSet else {
                        completionBox.call()
                        return
                    }
                    let readyURL: URL
                    if availability.isMissingLocalContent {
                        readyURL = try await cloudDownloads.download(path: ICloudSyncService.normalizedPathKey(for: file)) {
                            try await ICloudSyncService.ensureDownloaded(
                                at: file, placeholderURL: placeholderURL, timeoutSeconds: 25, maxTotalTimeoutSeconds: 60
                            )
                        }
                    } else {
                        if availability.canRequestDownload {
                            Task.detached(priority: .utility) {
                                ICloudSyncService.triggerDownloadIfNeeded(at: file, placeholderURL: nil)
                            }
                        }
                        readyURL = file
                    }
                    guard !flag.isSet else {
                        completionBox.call()
                        return
                    }
                    // 下载到位后再次复核真实路径、非常规目录与媒体扩展名白名单（防止云端下载物化出指向非媒体文件或工作区外的符号链接）
                    let serveURL: URL
                    let serveMime: String
                    if let canonicalRoot {
                        let resolvedReady = readyURL.resolvingSymlinksInPath().standardizedFileURL
                        var isDir: ObjCBool = false
                        let existsAndNotDir = FileManager.default.fileExists(atPath: resolvedReady.path, isDirectory: &isDir) && !isDir.boolValue
                        let allowedExt = WorkspaceAssetSchemeHandler.allowedExtensions.contains(resolvedReady.pathExtension.lowercased())
                        guard isPath(resolvedReady, insideRoot: canonicalRoot), existsAndNotDir, allowedExt else {
                            completionBox.call()
                            boxedTask.task.didReceive(
                                HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "0"])!
                            )
                            boxedTask.task.didFinish()
                            return
                        }
                        serveURL = resolvedReady
                        serveMime = mimeType(for: resolvedReady.pathExtension)
                    } else {
                        serveURL = readyURL
                        serveMime = mime
                    }
                    streamReadyLocalFile(
                        serveURL,
                        mime: serveMime,
                        boxedTask: boxedTask,
                        url: url,
                        rangeHeader: rangeHeader,
                        extraHeaders: extraHeaders,
                        flag: flag,
                        ioQueue: ioQueue,
                        completionBox: completionBox
                    )
                } catch {
                    guard !flag.isSet else {
                        completionBox.call()
                        return
                    }
                    completionBox.call()
                    let statusCode: Int = {
                        if let dl = error as? ICloudDownloadError, case .timedOut = dl { return 504 }
                        return 404
                    }()
                    boxedTask.task.didReceive(
                        HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "0"])!
                    )
                    boxedTask.task.didFinish()
                }
            }
            flag.setCancelHandler {
                downloadTask.cancel()
            }
            return
        }

        streamReadyLocalFile(
            file,
            mime: mime,
            boxedTask: boxedTask,
            url: url,
            rangeHeader: rangeHeader,
            extraHeaders: extraHeaders,
            flag: flag,
            ioQueue: ioQueue,
            completionBox: completionBox
        )
    }

    private static func streamReadyLocalFile(
        _ file: URL,
        mime: String,
        boxedTask: SendableSchemeTask,
        url: URL,
        rangeHeader: String?,
        extraHeaders: [String: String],
        flag: PreviewCancelFlag,
        ioQueue: DispatchQueue,
        completionBox: SendableMainClosure
    ) {
        ioQueue.async {
            func sendStatusAndFinish(_ statusCode: Int, headers: [String: String] = ["Content-Length": "0"]) {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard !flag.isSet else {
                            completionBox.call()
                            return
                        }
                        completionBox.call()
                        boxedTask.task.didReceive(
                            HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
                        )
                        boxedTask.task.didFinish()
                    }
                }
            }

            let fm = FileManager.default
            guard let size = (try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value else {
                sendStatusAndFinish(404)
                return
            }

            let parsedRange = PreviewByteRange.parse(rangeHeader, size: size)
            var status = 200
            var startOffset: Int64 = 0
            var length = size
            var headers = extraHeaders
            headers["Content-Type"] = mime
            headers["Accept-Ranges"] = "bytes"
            headers["Cache-Control"] = "no-cache"

            switch parsedRange {
            case .none:
                break
            case .unsatisfiable:
                headers["Content-Range"] = "bytes */\(size)"
                headers["Content-Length"] = "0"
                sendStatusAndFinish(416, headers: headers)
                return
            case .bytes(let first, let last):
                status = 206
                startOffset = first
                length = last - first + 1
                headers["Content-Range"] = "bytes \(first)-\(last)/\(size)"
            }
            headers["Content-Length"] = String(length)

            // 在发 200/206 响应头前先打开并定位文件句柄，打不开或 seek 失败时干净返回错误码，避免发送虚假的 Content-Length
            let handle: FileHandle
            do {
                handle = try FileHandle(forReadingFrom: file)
                if startOffset > 0 {
                    try handle.seek(toOffset: UInt64(startOffset))
                }
            } catch {
                sendStatusAndFinish(fm.fileExists(atPath: file.path) ? 500 : 404)
                return
            }
            defer { try? handle.close() }

            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            var alive = DispatchQueue.main.sync {
                MainActor.assumeIsolated { () -> Bool in
                    guard !flag.isSet else { return false }
                    boxedTask.task.didReceive(response)
                    return true
                }
            }

            var remaining = length
            var streamError: Error?
            while remaining > 0, alive, !flag.isSet {
                let count = Int(min(remaining, Int64(chunkSize)))
                do {
                    guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else {
                        streamError = CocoaError(.fileReadUnknown)
                        break
                    }
                    remaining -= Int64(chunk.count)
                    alive = DispatchQueue.main.sync {
                        MainActor.assumeIsolated { () -> Bool in
                            guard !flag.isSet else { return false }
                            boxedTask.task.didReceive(chunk)
                            return true
                        }
                    }
                } catch {
                    streamError = error
                    break
                }
            }

            let finalError = streamError
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    completionBox.call()
                    guard !flag.isSet else { return }
                    if let finalError {
                        boxedTask.task.didFailWithError(finalError)
                    } else {
                        boxedTask.task.didFinish()
                    }
                }
            }
        }
    }

    nonisolated private static let knownTypes: [String: String] = [
        "html": "text/html; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "svg": "image/svg+xml",
        "png": "image/png",
        "jpg": "image/jpeg",
        "jpeg": "image/jpeg",
        "gif": "image/gif",
        "webp": "image/webp",
        "heic": "image/heic",
        "heif": "image/heif",
        "tif": "image/tiff",
        "tiff": "image/tiff",
        "woff2": "font/woff2",
        "mp4": "video/mp4",
        "m4v": "video/x-m4v",
        "mov": "video/quicktime",
        "webm": "video/webm",
        "mp3": "audio/mpeg",
        "m4a": "audio/mp4",
        "wav": "audio/wav",
        "ogg": "audio/ogg",
        "aac": "audio/aac",
        "flac": "audio/flac",
    ]

    nonisolated static func mimeType(for ext: String) -> String {
        let low = ext.lowercased()
        if let known = knownTypes[low] { return known }
        return UTType(filenameExtension: low)?.preferredMIMEType ?? "application/octet-stream"
    }
}

private struct SendableMainClosure: @unchecked Sendable {
    let call: @MainActor () -> Void
    init(_ call: @MainActor @escaping () -> Void) {
        self.call = call
    }
}

private nonisolated final class PreviewCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    private var cancelHandler: (@Sendable () -> Void)?

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func setCancelHandler(_ handler: @escaping @Sendable () -> Void) {
        let shouldRunNow: Bool
        lock.lock()
        if flag {
            shouldRunNow = true
        } else {
            cancelHandler = handler
            shouldRunNow = false
        }
        lock.unlock()
        if shouldRunNow {
            handler()
        }
    }

    func set() {
        let handler: (@Sendable () -> Void)?
        lock.lock()
        flag = true
        handler = cancelHandler
        cancelHandler = nil
        lock.unlock()
        handler?()
    }
}

private struct SendableSchemeTask: @unchecked Sendable {
    let task: WKURLSchemeTask
}

private nonisolated enum PreviewByteRange: Sendable {
    /// 开放式 Range 请求（`bytes=N-`）单次 206 响应窗口上限（4 MiB），避免大视频一次性灌爆 WebContent 进程内存并阻塞尾部 moov 探测。
    private static let maxOpenEndedWindow: Int64 = 4 * 1024 * 1024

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
        if right.isEmpty {
            let cappedLast = min(size - 1, first + maxOpenEndedWindow - 1)
            return .bytes(first, cappedLast)
        }
        guard let last = Int64(right), last >= first else { return .unsatisfiable }
        return .bytes(first, min(last, size - 1))
    }
}

// MARK: - SwiftUI 预览视图（隔离世界桥接、导航安全拦截、直接行号同步与崩溃熔断）

/// 预览的网页视图。滚动条两头离上下边多远记在这里：系统会另加一份安全区，安全区变了（转屏）要重新算。
final class PreviewPageWebView: WKWebView {
    var indicatorEnds: (top: CGFloat, bottom: CGFloat) = (0, 0) {
        didSet { placeIndicator() }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        placeIndicator()
    }

    private func placeIndicator() {
        scrollView.setVerticalIndicatorEnds(top: indicatorEnds.top, bottom: indicatorEnds.bottom)
    }

    /// 滚一个像素再滚回来，让网页重算各个元素在屏幕上的位置。正在滚的不用。
    func nudge() {
        guard !scrollView.isTracking, !scrollView.isDecelerating else { return }
        let start = scrollView.contentOffset, step = CGPoint(x: start.x, y: start.y + 1 / max(1, traitCollection.displayScale))
        scrollView.contentOffset = step
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            if scrollView.contentOffset == step { scrollView.contentOffset = start }
        }
    }
}

/// 网页视图放在自己的控制器里，和编辑区一样，安全区才会一层层传下来。直接把视图交给 SwiftUI 的话，中间夹着的几层把它清成 0，
/// 系统不知道右边有刘海，滚动条就钻到后面去了（iOS 27.3 模拟器）。
final class PreviewPageController: UIViewController {
    let web: PreviewPageWebView

    init(web: PreviewPageWebView) {
        self.web = web
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() { view = web }
}

struct GFMPreviewWebView: UIViewControllerRepresentable {
    /// 这篇文稿的会话（`ObjectIdentifier(session)`）。换没换文稿看它，不看路径：仅路径写法改变时，
    /// 会话还是同一个，阅读位置、崩溃状态都不能重置（修复重构计划 2B）。
    let documentIdentity: ObjectIdentifier
    /// 取这篇文稿的正文，判定要渲染时才调，拿到的是那一刻的。不能放正文本身：顶栏胶囊每缩一帧这个视图就更新一次，SwiftUI 会把
    /// 新旧两份属性逐个比，全文也逐字比，11 万字一帧就要 260 毫秒（模拟器）。字改没改看 `revision`
    let markdown: () -> String
    let revision: Int
    let workspaceRootURL: URL?
    let documentDirectoryURL: URL?
    var isICloudWorkspace: Bool = false
    /// 预览新建或换到这篇文稿时从哪一行开始。用到时才算（外壳加载好、换了文稿时），拿到的是那一刻的值：
    /// 换文稿、从编辑切到预览的那一帧，SwiftUI 的 `onChange` 还没跑，提前算好的值是上一篇或上一个状态的（修复重构计划 2B）
    let initialLine: () -> Double
    let remoteMedia: RemoteMediaPolicy
    let bodyFontSize: CGFloat
    /// 一行字最宽多少，和编辑区一样（`EditorPreferences.maxTextWidth`）
    var maxTextWidth = EditorPreferences().maxTextWidth
    /// 顶栏占掉的高度。滚到某一行时，那一行停在它下面
    let topContentInset: CGFloat
    /// 文首另外空多少，只有停在最顶时看得到，和编辑区的 `textContainerInset.top` 是一回事
    var spaceAboveText: CGFloat = 0
    let bottomContentInset: CGFloat
    /// 文末留多少空。并排时和编辑区一样；不给就留大半页，只看预览时文末的短章节也滚得到顶。
    var spaceAfterEnd: CGFloat?
    /// 左右安全区（横屏刘海、iPad 浮动边栏）：预览铺满宽度，网页正文往里缩这么多。
    var leadingContentInset: CGFloat = 0
    var trailingContentInset: CGFloat = 0
    let scrollIndicatorTopInset: CGFloat
    let scrollIndicatorBottomInset: CGFloat
    let usesOLEDBlack: Bool
    let theme: AppTheme
    /// 打开链接：第二个参数指定在不在新标签页打开，nil 按设置
    let onOpenLink: (String, Bool?) -> Void
    /// 待办的方框能不能点。只读的不能，方框是灰的
    var allowsTasks = false
    /// 点了待办的方框：源码第几行、要改成做完还是没做完、网页上画着的正文。改好了交回新的正文和版本号，没改成为 nil
    var onSetTask: ((_ line: Int, _ isDone: Bool, _ shown: String) -> (text: String, revision: Int)?)?
    /// 预览滚动了：最顶端对应的源码行（带小数，并排滚动用），和最先看到的那一段从哪一行开始（大纲标「当前位置」用）
    let onScrollToLine: ((_ topLine: Double, _ readingLine: Int) -> Void)?
    /// 用户开始拖动预览：并排时从这时起由预览带编辑区滚（ScrollSyncLogic，和编辑区那一头同一套规则）
    var onUserBeganScrolling: (() -> Void)?
    /// 同一篇重画之前问一次要停在哪一行。平时没有，停在原处；整篇换过文字的才有。
    var lineAfterReplacement: (() -> Double?)?
    /// 滚动状态报给顶栏收起逻辑（ScrollChromeState）。取自网页视图自己的滚动视图，能分清按下、松手、停稳
    var onScrollChromeUpdate: ((ScrollChromeSample) -> Void)?
    /// 网页接连没了两次，停下了没有（`PreviewCrashLimit.hasStopped`）。停下、开始载入、画好、拆掉时各报一次
    var onCrashLimitReached: ((Bool) -> Void)?
    var onRegisterScrollToLineHandler: ((@escaping (Double) -> Void) -> Void)?
    var onRegisterFlashHandler: ((@escaping (Int) -> Void) -> Void)?
    var onRegisterReloadHandler: ((@escaping () -> Void) -> Void)?
    /// 问网页此刻停在源码哪一行（带小数）；还没画出这一篇时答 nil
    var onRegisterTopLineReader: ((@escaping () async -> Double?) -> Void)?
    var onRegisterView: ((@escaping () -> UIView?) -> Void)?
    /// 画好了哪一篇；网页没了、重新载入、换文稿、拆掉时为 nil，当场就报，可能正在更新视图。第二个参数是哪个网页视图
    var onRendered: ((_ document: ObjectIdentifier?, _ view: ObjectIdentifier) -> Void)?
    /// 开始重排时报 false；公式和图都补上了，也没有更新的一版等着画，报 true
    var onTypeset: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> PreviewPageController {
        let previewHandler = PreviewSchemeHandler()
        let assetHandler = WorkspaceAssetSchemeHandler()
        assetHandler.workspaceRootURL = workspaceRootURL
        assetHandler.fallbackDocumentDirectoryURL = documentDirectoryURL
        assetHandler.isICloudWorkspace = isICloudWorkspace
        context.coordinator.schemeHandler = previewHandler
        context.coordinator.assetHandler = assetHandler

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(previewHandler, forURLScheme: PreviewSchemeHandler.scheme)
        config.setURLSchemeHandler(assetHandler, forURLScheme: WorkspaceAssetSchemeHandler.scheme)
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.ignoresViewportScaleLimits = false

        // 桥接放在独立的 .defaultClient 内容世界，与页面 .page 全局隔离
        let bridgeScript = WKUserScript(
            source: Self.clientBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        )
        config.userContentController.addUserScript(bridgeScript)
        config.userContentController.add(
            WeakPreviewMessageHandler(target: context.coordinator),
            contentWorld: .defaultClient,
            name: "preview"
        )

        let webView = PreviewPageWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isFindInteractionEnabled = true
        webView.isOpaque = false
        let bg = EditorPreferences.previewBackgroundColor(usesOLEDBlack: usesOLEDBlack)
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.topEdgeEffect.style = .soft
        webView.indicatorEnds = (scrollIndicatorTopInset, scrollIndicatorBottomInset)
        webView.scrollView.bouncesZoom = false
        webView.scrollView.minimumZoomScale = 1.0
        webView.scrollView.maximumZoomScale = 1.0
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.overrideUserInterfaceStyle = theme.uiStyle
        Self.updateIndicatorStyle(of: webView)
        // 「跟随系统」时换深浅色不一定经过 updateUIViewController，挂在特征变化上
        webView.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (webView: WKWebView, _) in
            Self.updateIndicatorStyle(of: webView)
        }

        let coord = context.coordinator
        coord.webView = webView
        // 网页视图的滚动视图允许另设代理（WebKit 自己的代理另存一份），顶栏收起要知道按下、松手、停稳
        webView.scrollView.delegate = coord
        // 截图和滚动的入口在 `updateUIViewController` 里登记：建好视图紧接着就会调一次
        onRegisterReloadHandler? { [weak coord] in
            coord?.manualReloadAfterCrash()
        }
        onRegisterTopLineReader? { [weak coord] in await coord?.topLine() }
        coord.loadPreviewShell(remoteMedia: remoteMedia)
        return PreviewPageController(web: webView)
    }

    func updateUIViewController(_ page: PreviewPageController, context: Context) {
        let webView = page.web, coord = context.coordinator
        coord.parent = self
        coord.assetHandler?.workspaceRootURL = workspaceRootURL
        coord.assetHandler?.fallbackDocumentDirectoryURL = documentDirectoryURL
        coord.assetHandler?.isICloudWorkspace = isICloudWorkspace
        webView.overrideUserInterfaceStyle = theme.uiStyle

        let registeredIdentity = documentIdentity
        onRegisterView? { [weak coord] in
            guard let coord, coord.activeDocumentIdentity == registeredIdentity else { return nil }
            return coord.webView
        }
        onRegisterScrollToLineHandler? { [weak coord] line in
            guard let coord, coord.activeDocumentIdentity == registeredIdentity else { return }
            coord.scrollToLine(line)
        }
        onRegisterFlashHandler? { [weak coord] line in
            guard let coord, coord.activeDocumentIdentity == registeredIdentity else { return }
            coord.flashHeading(line)
        }

        let bg = EditorPreferences.previewBackgroundColor(usesOLEDBlack: usesOLEDBlack)
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        webView.indicatorEnds = (scrollIndicatorTopInset, scrollIndicatorBottomInset)

        let switchedDocument = coord.handleDocumentSwitchIfNeeded(to: documentIdentity)
        if coord.loadedRemoteMedia != remoteMedia {
            if !switchedDocument {
                coord.preserveScrollLineForShellReload()
            }
            coord.loadPreviewShell(remoteMedia: remoteMedia)
            return
        }
        if switchedDocument && coord.needsShellReload {
            coord.loadPreviewShell(remoteMedia: remoteMedia)
            return
        }

        if coord.updateBaseIfNeeded(), !switchedDocument {
            // 同一篇文稿跨目录移动：只换 <base> 不会让 WebKit 重新请求已经解析过的图片和视频，保留阅读位置重新渲染一次
            coord.invalidateRenderKeepingReadingPosition()
        }
        coord.updateIfNeeded()
    }

    /// 滚动条和 Safari 一样：深色背景用白的，浅色背景用黑的。WebKit 只替不透明的网页视图按背景挑颜色，
    /// 透明的一律给黑的，在黑底上看不见；设成 `.default` 等于交还给它挑，还是黑的，所以这里要写明。
    private static func updateIndicatorStyle(of webView: WKWebView) {
        webView.scrollView.indicatorStyle = webView.traitCollection.userInterfaceStyle == .dark ? .white : .black
    }

    static func dismantleUIViewController(_ page: PreviewPageController, coordinator: Coordinator) {
        let webView = page.web, parent = coordinator.parent
        parent.onRendered?(nil, ObjectIdentifier(coordinator))
        // 正在更新视图，等这一轮过了再报
        Task { @MainActor in parent.onCrashLimitReached?(false) }
        coordinator.webView = nil
        coordinator.cancelPendingRender()
        webView.stopLoading()
        webView.scrollView.delegate = nil
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "preview", contentWorld: .defaultClient)
    }

    /// 注入到 `WKContentWorld.defaultClient` 独立世界的桥接脚本：
    /// 滚动检测、链接/热区/SVG 点击拦截均在独立世界内完成；不向页面暴露原生处理器。
    /// 页内 `#锚点` 例外：这里只拦默认行为，解析和滚动由页面世界的 `preview.js`（`scrollToAnchor`）做。
    private static let clientBridgeScript = """
    (() => {
      const handler = () => window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.preview;
      const post = (msg) => { const h = handler(); if (h) h.postMessage(msg); };
      const anchorOffset = () => Number(document.documentElement.dataset.scrollAnchorOffset || 0) || 0;
      const topOf = (el) => el.getBoundingClientRect().top + window.scrollY;
      // 正文开头那一行连着文首的留白一起算，和 preview.js 的 startOf 一样。
      // 可见区最顶端。line：那里对应的源码行（带小数）。readingLine：最先看到的那一段从哪一行开始；
      // 下一段离顶端不到 24px（标题的上边距）时，上面露出来的只是两段之间的空白，算下一段。
      function topLines() {
        const els = document.querySelectorAll('[data-line]');
        const y = window.scrollY + anchorOffset();
        const space = Number(document.documentElement.dataset.spaceAboveText || 0) || 0;
        let prev = null, prevLine = 0, prevTop = 0, next = null, nextLine = 0, firstLine = null, firstTop = 0;
        for (const el of els) {
          if (el.closest && el.closest('section.footnotes')) continue;
          const line = Number(el.getAttribute('data-line'));
          if (Number.isNaN(line)) continue;
          if (firstLine === null) { firstLine = line; firstTop = topOf(el) - space; }
          const top = line === firstLine ? firstTop : topOf(el);
          if (top <= y + 0.5) { prev = el; prevLine = line; prevTop = top; }
          else { next = el; nextLine = line; break; }
        }
        const readingLine = next && topOf(next) <= y + 24 ? nextLine : prevLine;
        if (!prev) return { line: 0, readingLine };
        if (!next || nextLine === prevLine) return { line: prevLine, readingLine };
        const a = prevTop, b = topOf(next);
        return { line: prevLine + (b > a ? (y - a) / (b - a) : 0) * (nextLine - prevLine), readingLine };
      }

      // 音视频占着页面上哪几块：在上面横着拖是拖进度条，右滑返回要让开
      const reportMedia = () => post({ type: 'media', frames: Array.from(document.querySelectorAll('video, audio'), (el) => {
        const r = el.getBoundingClientRect();
        return [r.left + window.scrollX, r.top + window.scrollY, r.width, r.height];
      }) });

      document.addEventListener('mdmde-preview-status', (ev) => {
        const d = ev && ev.detail;
        if (!d || (d.type !== 'ready' && d.type !== 'shown' && d.type !== 'rendered')) return;
        post(d);
        if (d.type === 'ready') new ResizeObserver(reportMedia).observe(document.getElementById('content'));
        else reportMedia();
      });

      // 待办的方框：先拦下来，不当场变。App 改好源码再换过去（MDPreview.setTask），没改成就还是原来的样子
      document.addEventListener('click', (event) => {
        const box = event.target && event.target.closest ? event.target.closest('input[data-task]') : null;
        if (!box) return;
        event.preventDefault();
        post({
          type: 'task', line: Number(box.dataset.task), done: box.checked,
          serial: Number(document.documentElement.dataset.renderSerial || 0),
        });
      }, true);

      // 代码块的拷贝按钮（preview.js 的 addCopyButtons 放的，用标签写不出 <button>；图表里画的不算）。拷的是页面上的代码，
      // 末尾那个换行不带：贴进终端不会直接执行
      document.addEventListener('click', (event) => {
        const button = event.target && event.target.closest ? event.target.closest('.mdmde-code > button.mdmde-copy') : null;
        const code = button && !button.closest('.mermaid-block') && button.parentElement.querySelector(':scope > pre > code');
        if (!code) return;
        // 代码块可以被文稿用标签套进链接里：点按钮只拷贝，下面接链接的那段和页面里的监听都不再收到
        event.preventDefault();
        event.stopImmediatePropagation();
        post({ type: 'copy', text: code.textContent.replace(/\\n$/, '') });
        // 换成勾停两秒。连着点的从最后一下算
        button.classList.add('is-copied');
        clearTimeout(button.copiedTimer);
        button.copiedTimer = setTimeout(() => button.classList.remove('is-copied'), 2000);
      }, true);

      let scrollRaf = 0;
      // 手指按上预览（或用触控板滚）时，程序滚动留下的「不回报」窗口作废：接下来是人在滚，要马上报，
      // 编辑区才能立刻跟上（编辑区那一头的程序滚动标记是同步清掉的，两边一样快）
      const userTouched = () => { document.documentElement.dataset.ignoreScrollUntil = '0'; };
      window.addEventListener('touchstart', userTouched, { passive: true, capture: true });
      window.addEventListener('wheel', userTouched, { passive: true, capture: true });
      window.addEventListener('scroll', () => {
        const until = Number(document.documentElement.dataset.ignoreScrollUntil || 0) || 0;
        if (Date.now() < until) return;
        if (scrollRaf) return;
        scrollRaf = requestAnimationFrame(() => {
          scrollRaf = 0;
          post({ type: 'scroll', ...topLines() });
        });
      }, { passive: true });

      // 文稿里原样写的地址，没有为 null。公式、图表里的链接是 SVG 的，地址可能写在 xlink:href 上
      const writtenHref = (el) => el.getAttribute('href') ?? el.getAttributeNS('http://www.w3.org/1999/xlink', 'href') ?? el.getAttribute('xlink:href');
      document.addEventListener('click', (event) => {
        const target = event.target && event.target.closest ? event.target.closest('a, area') : null;
        const href = target && writtenHref(target);
        if (!href) return;
        event.preventDefault();
        // 页内锚点（标题、脚注）只拦默认行为：同一次点击冒泡到 document 时，页面世界的 preview.js 解析并滚动
        //（标题 id 带 user-content- 前缀，解析规则只在那边维护）。两边都滚会抢同一段平滑滚动
        if (href.startsWith('#')) return;
        post({ type: 'link', href });
      }, true);

      // 长按菜单、导航交给 App 的是解析过的地址：多出来的 ../ 没有了，iCloud:// 这样的开头变成了小写。照它找回文稿里原样写的。
      // 解析以后一样的有好几个时，取刚才按着的那一个
      let pressed = null;
      for (const type of ['touchstart', 'pointerdown']) {
        window.addEventListener(type, (event) => {
          pressed = event.target && event.target.closest ? event.target.closest('a, area') : null;
        }, { passive: true, capture: true });
      }
      // 两边编码的字不一样多，解开了比
      const decoded = (address) => address.replace(/(?:%[0-9a-f]{2})+/gi, (bytes) => { try { return decodeURIComponent(bytes); } catch (e) { return bytes; } });
      // SVG 的链接不在 document.links 里，它的 href 也不是字符串：都自己照基址解析
      const resolved = (href) => { try { return new URL(href, document.baseURI).href; } catch (e) { return null; } };
      globalThis.linkAt = (address) => {
        const wanted = decoded(address), links = Array.from(document.querySelectorAll('a, area')).filter((el) => writtenHref(el) !== null);
        const found = (links.includes(pressed) ? [pressed, ...links] : links).find((el) => {
          const href = resolved(writtenHref(el));
          return href !== null && decoded(href) === wanted;
        });
        return found ? writtenHref(found) : null;
      };
    })();
    """

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, UIScrollViewDelegate {
        var parent: GFMPreviewWebView
        weak var webView: WKWebView?
        var schemeHandler: PreviewSchemeHandler?
        var assetHandler: WorkspaceAssetSchemeHandler?

        private var isPageReady = false
        private(set) var loadedRemoteMedia = RemoteMediaPolicy.blocked
        private(set) var activeDocumentIdentity: ObjectIdentifier
        private var lastBaseURL: String = ""
        private var lastRenderedDocumentIdentity: ObjectIdentifier?
        private var lastRenderedRevision: Int = -1
        /// 第几次渲染：网页说「字换上了」时带回来，认得出是不是最新这一次
        private var renderSerial = 0
        /// 网页上画着的（或者正在画的）正文
        private var renderedText = ""
        /// 字已经换上的是第几次重排
        private var shownSerial = 0
        /// 页面上此刻是哪一篇的字
        private var shownDocumentIdentity: ObjectIdentifier?
        private var lastAllowsTasks: Bool?
        private var lastOLED: Bool?
        private var lastFontSize: CGFloat?
        private var lastMaxTextWidth: Double?
        private var lastTopInset: CGFloat?
        private var lastBottomInset: CGFloat?
        private var lastSpaceAfterEnd: CGFloat?
        private var lastLeadingInset: CGFloat = 0
        private var lastTrailingInset: CGFloat = 0
        private var lastReportedTopLine: Double = 0
        private var lastSyncedLine: Double?
        /// 网页正在画的那一遍，字到了屏幕上才清掉（公式和图随后补，不算在里面）
        private var renderTask: Task<Void, Never>?
        private var crashLimit = PreviewCrashLimit()
        /// 此刻。用例换掉它，不用真的等。
        var now: () -> ContinuousClock.Instant = { .now }
        /// 这个窗口在不在后台。用例换掉它，不用真的退出去。
        lazy var isInBackground: () -> Bool = { [weak self] in self?.webView?.window?.windowScene?.activationState == .background }
        /// 音视频占着页面上哪几块。
        private var mediaFrames: [CGRect] = []

        /// 页面上这一点（滚动视图的坐标）是不是音视频。
        func hasMedia(at point: CGPoint) -> Bool { mediaFrames.contains { $0.contains(point) } }

        var needsShellReload: Bool {
            !isPageReady && webView?.isLoading != true
        }

        init(_ parent: GFMPreviewWebView) {
            self.parent = parent
            self.activeDocumentIdentity = parent.documentIdentity
            self.lastReportedTopLine = parent.initialLine()
            self.loadedRemoteMedia = parent.remoteMedia
            super.init()
            NotificationCenter.default.addObserver(
                self, selector: #selector(sceneWillEnterForeground), name: UIScene.willEnterForegroundNotification, object: nil
            )
        }

        /// 换了文稿（会话不同）时复位上一篇留下的崩溃计数、目标同步行与滚动基线，避免串稿或熔断横幅卡死在新文稿上。
        /// 同一篇文稿只更改大小写或Unicode规范化形式时，阅读位置和崩溃状态都不动（修复重构计划 2B）。
        func handleDocumentSwitchIfNeeded(to identity: ObjectIdentifier) -> Bool {
            guard activeDocumentIdentity != identity else { return false }
            activeDocumentIdentity = identity
            lastSyncedLine = nil
            lastReportedTopLine = parent.initialLine()
            crashLimit.startOver()
            // 这就要换成另一篇的字了。不作废的话，马上又换回来时会当成还画着这一篇，其实屏幕上是另一篇
            shownDocumentIdentity = nil
            parent.onRendered?(nil, ObjectIdentifier(self))
            return true
        }

        /// 要重新载入、重新画之前，记住现在停的那一行：程序滚过去以后没再动过就是那里，不然是人滚到的地方。
        func preserveScrollLineForShellReload() {
            lastSyncedLine = lastSyncedLine ?? lastReportedTopLine
        }

        /// 下一次 `updateIfNeeded` 当作首次渲染，滚回现在读到的那一行。
        func invalidateRenderKeepingReadingPosition() {
            preserveScrollLineForShellReload()
            lastRenderedRevision = -1
        }

        func cancelPendingRender() {
            renderTask?.cancel()
            renderTask = nil
        }

        func loadPreviewShell(remoteMedia: RemoteMediaPolicy) {
            cancelPendingRender()
            isPageReady = false
            loadedRemoteMedia = remoteMedia
            schemeHandler?.remoteMedia = remoteMedia
            lastBaseURL = ""
            lastRenderedDocumentIdentity = nil
            shownDocumentIdentity = nil
            parent.onRendered?(nil, ObjectIdentifier(self))
            // 可能正在更新视图，等这一轮过了再报
            Task { @MainActor in
                // 停下以后改了设置也会载入，画好了横幅才收：没画好又没了，不能只剩一片空白
                self.parent.onCrashLimitReached?(self.crashLimit.hasStopped)
            }
            lastRenderedRevision = -1
            lastAllowsTasks = nil
            lastOLED = nil
            lastFontSize = nil
            lastMaxTextWidth = nil
            lastTopInset = nil
            lastBottomInset = nil
            let suffix = remoteMedia == .blocked ? "" : "?\(PreviewSchemeHandler.remoteMediaQueryName)=\(remoteMedia.rawValue)"
            let url = URL(string: "\(PreviewSchemeHandler.origin)index.html\(suffix)")!
            webView?.load(URLRequest(url: url))
        }

        func manualReloadAfterCrash() {
            crashLimit.startOver()
            loadPreviewShell(remoteMedia: parent.remoteMedia)
        }

        /// 返回基地址是不是从已经用过的值换成了别的（同一篇文稿跨目录移动）；外壳刚加载好时第一次设置不算。
        @discardableResult
        func updateBaseIfNeeded() -> Bool {
            guard isPageReady, let assetHandler, let webView else { return false }
            let nextBase = assetHandler.baseURL(for: parent.documentDirectoryURL)
            guard nextBase != lastBaseURL else { return false }
            let movedFromUsedBase = !lastBaseURL.isEmpty
            lastBaseURL = nextBase
            webView.callAsyncJavaScript(
                "MDPreview.setBase(base); return 0;",
                arguments: ["base": nextBase],
                in: nil,
                in: .page,
                completionHandler: nil
            )
            return movedFromUsedBase
        }

        /// 滚到源码第 line 行（带小数）。并排时跟着编辑区滚走这里，和编辑区那一头（`EditorViewController.syncScroll`）
        /// 做的事一样：正在惯性滚动的先停下，再滚到位；页面上的程序滚动不回报位置（ignoreScrollUntil）。
        /// 发不发、多小的变化不发，由 ScrollSyncLogic 统一管，这里只略过完全相同的行号。
        func scrollToLine(_ line: Double) {
            guard line.isFinite else { return }
            guard isPageReady, let webView else {
                // 外壳尚未就绪时暂存目标行，待首次渲染到位后立即跳过去
                lastSyncedLine = line
                return
            }
            if let lastSyncedLine, abs(lastSyncedLine - line) < 0.0005 { return }
            lastSyncedLine = line
            let scrollView = webView.scrollView
            if scrollView.isDecelerating {
                scrollView.setContentOffset(scrollView.contentOffset, animated: false)
            }
            webView.evaluateJavaScript("MDPreview.scrollToLine(\(line)); 0", in: nil, in: .page, completionHandler: nil)
        }

        /// 从大纲跳到的标题弹一下（`preview.js` 的 `flashHeading`）。
        func flashHeading(_ line: Int) {
            guard isPageReady, let webView else { return }
            webView.evaluateJavaScript("MDPreview.flashHeading(\(line)); 0", in: nil, in: .page, completionHandler: nil)
        }

        /// 网页此刻停在源码哪一行（带小数），是 `scrollToLine` 的反算。还没画出这一篇、问不到时为 nil。
        func topLine() async -> Double? {
            guard isPageReady, let webView, lastRenderedDocumentIdentity == activeDocumentIdentity else { return nil }
            return try? await webView.callAsyncJavaScript("return MDPreview.topLine()", contentWorld: .page) as? Double
        }

        /// 网页和 `parent` 此刻的样子对不上的，换过去。视图更新、网页就绪、画完一遍时各来比一次。
        func updateIfNeeded() {
            guard isPageReady, let webView else { return }

            let usesOLEDBlack = parent.usesOLEDBlack
            if lastOLED != usesOLEDBlack {
                lastOLED = usesOLEDBlack
                webView.evaluateJavaScript("MDPreview.setOLED(\(usesOLEDBlack ? "true" : "false")); 0", in: nil, in: .page, completionHandler: nil)
            }

            let allowsTasks = parent.allowsTasks
            if lastAllowsTasks != allowsTasks {
                lastAllowsTasks = allowsTasks
                webView.evaluateJavaScript("MDPreview.setTasksEnabled(\(allowsTasks)); 0", in: nil, in: .page, completionHandler: nil)
            }

            let bodyFontSize = parent.bodyFontSize
            if lastFontSize == nil || abs((lastFontSize ?? 0) - bodyFontSize) > 0.25 {
                lastFontSize = bodyFontSize
                webView.evaluateJavaScript("MDPreview.setFontSize(\(bodyFontSize)); 0", in: nil, in: .page, completionHandler: nil)
            }

            let maxTextWidth = parent.maxTextWidth
            if lastMaxTextWidth != maxTextWidth {
                lastMaxTextWidth = maxTextWidth
                webView.evaluateJavaScript("MDPreview.setMaxTextWidth(\(maxTextWidth)); 0", in: nil, in: .page, completionHandler: nil)
            }

            let topInset = parent.topContentInset, bottomInset = parent.bottomContentInset
            let leadingInset = parent.leadingContentInset, trailingInset = parent.trailingContentInset, spaceAfterEnd = parent.spaceAfterEnd
            if lastTopInset == nil
                || abs((lastTopInset ?? 0) - topInset) > 0.5
                || abs((lastBottomInset ?? 0) - bottomInset) > 0.5
                || lastSpaceAfterEnd != spaceAfterEnd
                || abs(lastLeadingInset - leadingInset) > 0.5
                || abs(lastTrailingInset - trailingInset) > 0.5
            {
                lastTopInset = topInset
                lastBottomInset = bottomInset
                lastSpaceAfterEnd = spaceAfterEnd
                lastLeadingInset = leadingInset
                lastTrailingInset = trailingInset
                let end = spaceAfterEnd.map { "\($0)" } ?? "null"
                webView.evaluateJavaScript(
                    "MDPreview.setContentInsets(\(topInset + parent.spaceAboveText), \(bottomInset), \(topInset), \(leadingInset), \(trailingInset), \(end)); 0",
                    in: nil,
                    in: .page,
                    completionHandler: nil
                )
            }

            let switchesDocument = lastRenderedDocumentIdentity != parent.documentIdentity
            guard switchesDocument || lastRenderedRevision != parent.revision else { return }
            // 同一篇还在画，这一版先不发：开始了停不下来，发了只会排队。画完再来比，那时取最新的，中间几版不画
            guard switchesDocument || renderTask == nil else { return }
            let firstRender = switchesDocument || lastRenderedRevision == -1
            lastRenderedDocumentIdentity = parent.documentIdentity
            lastRenderedRevision = parent.revision
            let keptLine = parent.lineAfterReplacement?()
            let targetLine = firstRender ? (keptLine ?? lastSyncedLine ?? parent.initialLine()) : keptLine
            if let targetLine { lastReportedTopLine = targetLine }
            // 以前跳到的行号是照旧文字数的，留着的话，再跳到同一个行号会被当成已经在那儿了
            if keptLine != nil { lastSyncedLine = nil }
            renderMarkdown(parent.markdown(), line: targetLine)
        }

        private func renderMarkdown(_ markdown: String, line: Double?) {
            guard let webView else { return }
            renderTask?.cancel()
            renderSerial += 1
            renderedText = markdown
            parent.onTypeset?(false)
            var options: [String: Any] = ["serial": renderSerial]
            if let line { options["line"] = line }
            renderTask = Task { @MainActor [weak self, weak webView] in
                guard !Task.isCancelled, let webView else { return }
                // 不等 `render` 答应的那一声：那要等公式和图，它们慢，来了新的一版该让路。出错了也往下走，不能从此不再更新
                _ = try? await webView.callAsyncJavaScript(
                    "MDPreview.render(markdown, options); return 0;",
                    arguments: ["markdown": markdown, "options": options],
                    in: nil,
                    contentWorld: .page
                )
                // 网页没了、重新载入了，不去新的那一页上等
                guard !Task.isCancelled else { return }
                await self?.reachScreen()
                guard let self, !Task.isCancelled else { return }
                renderTask = nil
                updateIfNeeded()
            }
        }

        // MARK: WKNavigationDelegate（主文档以外全部拦截，导航开始立即清空就绪态）

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            isPageReady = false
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if navigationAction.targetFrame?.isMainFrame == true,
               navigationAction.navigationType == .other,
               url.scheme == PreviewSchemeHandler.scheme,
               url.host() == "app",
               url.path == "/index.html"
            {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
            openLink(at: url)
        }

        /// 文稿里原样写的链接，`url` 是网页解析过的。
        func link(at url: URL) async -> String {
            let written = try? await webView?.callAsyncJavaScript(
                "return linkAt(address)", arguments: ["address": url.absoluteString], in: nil, contentWorld: .defaultClient
            ) as? String
            return written ?? WorkspaceAssetSchemeHandler.link(fromResolved: url)
        }

        private func openLink(at url: URL) {
            Task { parent.onOpenLink(await link(at: url), nil) }
        }

        // MARK: WKUIDelegate（拦截 _blank 与长按链接预取）

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url { openLink(at: url) }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
            completionHandler: @escaping @MainActor @Sendable (UIContextMenuConfiguration?) -> Void
        ) {
            guard let url = elementInfo.linkURL else { return completionHandler(nil) }
            Task { completionHandler(menu(for: await link(at: url))) }
        }

        /// 长按链接的菜单，页内锚点没有。
        func menu(for link: String) -> UIContextMenuConfiguration? {
            let destination = LinkDestination(href: link)
            if case .here = destination { return nil }
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                let openAction = UIAction(title: "打开链接", image: UIImage(systemName: "arrow.up.right.square")) { _ in
                    self?.parent.onOpenLink(link, nil)
                }
                let copyText = LinkAddress.copyable(link)
                let copyAction = UIAction(title: "拷贝链接", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = copyText
                }
                let alternate = LinkActionModule.alternateTabAction(for: link) { self?.parent.onOpenLink($0, $1) }
                return UIMenu(children: [openAction, alternate, copyAction].compactMap(\.self))
            }
        }

        // MARK: WKScriptMessageHandler（仅接收来自主框架预览外壳的消息）

        /// 等网页里刚换上的真的到了屏幕上：让它自己再画两帧。不能按固定的时间等，刚建的网页要先把整页交出来，
        /// 字换上以后还要两三百毫秒才看得见（iOS 27.3 模拟器）。
        /// 看不见的网页不画（拆下来了、App 在后台），不等它：等的时候留着网页视图不放，拆下来的就再也放不掉了。
        private func reachScreen() async {
            _ = try? await webView?.callAsyncJavaScript(
                """
                if (document.hidden) return;
                const wait = new AbortController();
                await new Promise((done) => {
                  requestAnimationFrame(() => requestAnimationFrame(done));
                  document.addEventListener('visibilitychange', done, { signal: wait.signal });
                });
                wait.abort();
                """,
                arguments: [:], in: nil, contentWorld: .page
            )
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  message.frameInfo.securityOrigin.protocol == PreviewSchemeHandler.scheme,
                  message.frameInfo.securityOrigin.host == "app"
            else { return }
            guard let dict = message.body as? [String: Any], let type = dict["type"] as? String else { return }

            switch type {
            case "ready":
                isPageReady = true
                lastBaseURL = ""
                updateBaseIfNeeded()
                updateIfNeeded()
            case "shown":
                guard (dict["serial"] as? NSNumber)?.intValue == renderSerial, let identity = lastRenderedDocumentIdentity else { return }
                shownSerial = renderSerial
                shownDocumentIdentity = identity
                Task {
                    await self.reachScreen()
                    // 等的时候换走又换回来的不算，字还没换回来。同一篇又画了一版的照样算，不然一直打字就一直不算画好
                    if self.webView != nil, self.lastRenderedDocumentIdentity == identity, self.shownDocumentIdentity == identity {
                        self.parent.onRendered?(identity, ObjectIdentifier(self))
                    }
                }
            case "media":
                mediaFrames = (dict["frames"] as? [[Double]] ?? []).filter { $0.count == 4 }.map {
                    CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3])
                }
            case "rendered":
                crashLimit.pageDidDraw(at: now())
                parent.onCrashLimitReached?(crashLimit.hasStopped)
                // 换文稿时，上一篇的这一声可能刚好迟到
                let serial = renderSerial
                guard shownSerial == serial else { return }
                Task {
                    await self.reachScreen()
                    // 画的途中又改了的，还要再画一遍，不算排好
                    if self.webView != nil, self.renderSerial == serial, self.lastRenderedRevision == self.parent.revision {
                        self.parent.onTypeset?(true)
                    }
                }
            case "scroll":
                // 刚切到另一篇、字还没换上，网页还在上一篇里滑着：那是上一篇的行号，不能记到这一篇名下
                if shownDocumentIdentity == activeDocumentIdentity, let line = (dict["line"] as? NSNumber)?.doubleValue,
                   let readingLine = (dict["readingLine"] as? NSNumber)?.intValue {
                    lastSyncedLine = nil
                    lastReportedTopLine = line
                    parent.onScrollToLine?(line, readingLine)
                }
            case "task":
                // 新的一版已经发过去、网页还没换上时，点到的是旧的那一版
                guard (dict["serial"] as? NSNumber)?.intValue == renderSerial, lastRenderedDocumentIdentity == activeDocumentIdentity,
                      let line = (dict["line"] as? NSNumber)?.intValue, let isDone = dict["done"] as? Bool,
                      let changed = parent.onSetTask?(line, isDone, renderedText) else { return }
                // 只差方框里的一个字，换一下方框就是新的样子。整页重画的话，图要重新载入，还没画到的公式又收起来，正文会跳
                renderedText = changed.text
                lastRenderedRevision = changed.revision
                webView?.evaluateJavaScript("MDPreview.setTask(\(line), \(isDone)); 0", in: nil, in: .page, completionHandler: nil)
            case "copy":
                // 只读的、正在换的文稿也照拷：拷的是点按时网页上的字，不经过源码
                guard let text = dict["text"] as? String else { return }
                UIPasteboard.general.string = text
                UIAccessibility.post(notification: .announcement, argument: "已拷贝")
            case "link":
                if let href = dict["href"] as? String {
                    parent.onOpenLink(href, nil)
                }
            default:
                break
            }
        }

        // MARK: 滚动状态报给顶栏收起逻辑（Chrome 式跟手收起）

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            parent.onScrollChromeUpdate?(ScrollChromeSample(.scrolled, scrollView: scrollView))
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            lastSyncedLine = nil
            parent.onUserBeganScrolling?()
            parent.onScrollChromeUpdate?(ScrollChromeSample(.dragBegan, scrollView: scrollView))
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            parent.onScrollChromeUpdate?(ScrollChromeSample(decelerate ? .dragEnded : .scrollEnded, scrollView: scrollView))
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            parent.onScrollChromeUpdate?(ScrollChromeSample(.scrollEnded, scrollView: scrollView))
        }

        // MARK: 网页进程没了：自动重新载入，接连没了两次就停下（PreviewCrashLimit）

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            cancelPendingRender()
            isPageReady = false
            lastRenderedDocumentIdentity = nil
            lastRenderedRevision = -1
            preserveScrollLineForShellReload()
            // 网页空了，不能还算画好：总览的缩略图会照着拍成一片白
            parent.onRendered?(nil, ObjectIdentifier(self))
            // 后台里的网页常被系统收走，当场载入多半又被收走。回到前台再载入，也不算文稿的问题
            guard !isInBackground() else { return }
            guard crashLimit.pageDidCrash(at: now()) else {
                parent.onCrashLimitReached?(true)
                return
            }
            loadPreviewShell(remoteMedia: parent.remoteMedia)
        }

        /// 回到前台：在后台没了的这时载入。挂起以后才没了的，系统可能在这之后才告诉，也从头数。停下了的不自己再试。
        @objc private func sceneWillEnterForeground(_ notification: Notification) {
            guard let scene = webView?.window?.windowScene, notification.object as? UIScene === scene, !crashLimit.hasStopped else { return }
            crashLimit.startOver()
            if needsShellReload { loadPreviewShell(remoteMedia: parent.remoteMedia) }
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
