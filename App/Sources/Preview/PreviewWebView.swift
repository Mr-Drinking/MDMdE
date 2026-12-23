// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 真实 GFM 预览视图（ADR-003 / ADR-013）：
//   · 双 Scheme 来源隔离：外壳静态资源走 mdmde-preview://app/，工作区图片/音视频走独立 mdmde-asset://ws/；
//   · 严格路径边界与符号链接校验 + 媒体扩展名白名单 + sandbox CSP，杜绝越权读取与同源脚本注入；
//   · 默认 CSP 屏蔽远程图片/媒体加载，放行哪些按设置里选的那一档（RemoteMediaPolicy）；
//   · 导航全拦截（仅放行外壳 index.html）、WKContentWorld.defaultClient 桥接隔离、WKUIDelegate 禁预取；
//   · 网页进程连续崩溃两次熔断停止重载、任务可取消、直接行号滚动通道避免长文主线程比对字符串。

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

    let distRoot: URL?
    private let resolvedDistRoot: URL?
    var remoteMedia = RemoteMediaPolicy.blocked
    private var active: [ObjectIdentifier: PreviewCancelFlag] = [:]
    private let ioQueue = DispatchQueue(label: "mdmde.preview.scheme.io", qos: .userInitiated)

    override init() {
        let dist = Bundle.main.url(forResource: "dist", withExtension: nil)
        self.distRoot = dist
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
        let parts = rawPath.split(separator: "/").map(String.init)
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
        let rootPath = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        if canonicalDoc == canonicalRoot || canonicalDoc + "/" == rootPath {
            return Self.origin
        }
        let rel = String(canonicalDoc.dropFirst(rootPath.count))
        let encoded = rel
            .split(separator: "/")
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

    func resolveAsset(_ url: URL) -> URL? {
        resolveAssetLocation(url)?.fileURL
    }

    func resolveAssetLocation(_ url: URL) -> ResolvedAsset? {
        guard url.scheme == Self.scheme, url.host() == "ws" else { return nil }
        guard let root = workspaceRootURL ?? fallbackDocumentDirectoryURL else { return nil }
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        // 先把根目录规范到磁盘真实大小写，防止末段为未下载的 `.icloud` 占位符时 candidate 拿不到 canonicalPathKey 导致前缀比对误拒
        let canonicalRoot = URL(fileURLWithPath: PreviewSchemeSupport.canonicalPath(of: resolvedRoot), isDirectory: true)

        let rawPath = url.path(percentEncoded: false)
        var parts: [String] = []
        for component in rawPath.split(separator: "/") {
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

    static func canonicalPath(of url: URL) -> String {
        (try? url.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? url.path
    }

    static func isPath(_ candidate: URL, insideRoot root: URL) -> Bool {
        let c = canonicalPath(of: candidate)
        let r = canonicalPath(of: root)
        if c == r { return true }
        let prefix = r.hasSuffix("/") ? r : r + "/"
        return c.hasPrefix(prefix)
    }

    @MainActor
    static func finishError(
        _ task: WKURLSchemeTask,
        id: ObjectIdentifier,
        status: Int,
        url: URL?,
        fallbackOrigin: String,
        headers: [String: String] = [:],
        active: inout [ObjectIdentifier: PreviewCancelFlag]
    ) {
        guard active.removeValue(forKey: id) != nil else { return }
        let target = url ?? URL(string: fallbackOrigin)!
        var fields = headers
        fields["Content-Length"] = "0"
        task.didReceive(HTTPURLResponse(url: target, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!)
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
                        readyURL = try await PreviewCloudDownloadCoordinator.shared.download(
                            file: file,
                            placeholderURL: placeholderURL
                        )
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

/// 预览媒体按需下载去重器：同一云端音视频/图片的并发 Range 请求共享一次底层下载任务，
/// 单个等待者取消时立刻解除自身挂起且不误伤其余请求；全部等待者均取消后才取消底层下载任务。
private actor PreviewCloudDownloadCoordinator {
    static let shared = PreviewCloudDownloadCoordinator()

    private final class InFlightEntry {
        let id = UUID()
        let task: Task<URL, Error>
        var waiters: [UUID: CheckedContinuation<URL, Error>] = [:]
        init(task: Task<URL, Error>) { self.task = task }
    }

    private var inFlight: [String: InFlightEntry] = [:]

    func download(file: URL, placeholderURL: URL?) async throws -> URL {
        if Task.isCancelled { throw ICloudDownloadError.cancelled }
        let key = ICloudSyncService.normalizedPathKey(for: file)
        let waiterID = UUID()
        let entryID: UUID
        if let existing = inFlight[key] {
            entryID = existing.id
        } else {
            let task = Task<URL, Error> {
                try await ICloudSyncService.ensureDownloaded(
                    at: file,
                    placeholderURL: placeholderURL,
                    timeoutSeconds: 25,
                    maxTotalTimeoutSeconds: 60
                )
            }
            let created = InFlightEntry(task: task)
            inFlight[key] = created
            entryID = created.id
            Task { [key, entryID] in
                let result: Result<URL, Error>
                do {
                    result = .success(try await task.value)
                } catch {
                    result = .failure(error)
                }
                self.finish(key: key, entryID: entryID, result: result)
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: ICloudDownloadError.cancelled)
                    cancelIfUnused(key: key, entryID: entryID)
                } else if let current = inFlight[key], current.id == entryID {
                    current.waiters[waiterID] = continuation
                } else {
                    continuation.resume(throwing: ICloudDownloadError.cancelled)
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiterID, forKey: key, entryID: entryID) }
        }
    }

    private func finish(key: String, entryID: UUID, result: Result<URL, Error>) {
        guard let entry = inFlight[key], entry.id == entryID else { return }
        inFlight.removeValue(forKey: key)
        let waiters = entry.waiters.values
        entry.waiters.removeAll()
        for continuation in waiters {
            continuation.resume(with: result)
        }
    }

    private func cancelWaiter(_ id: UUID, forKey key: String, entryID: UUID) {
        guard let entry = inFlight[key], entry.id == entryID else { return }
        guard let continuation = entry.waiters.removeValue(forKey: id) else { return }
        continuation.resume(throwing: ICloudDownloadError.cancelled)
        cancelIfUnused(key: key, entryID: entryID)
    }

    private func cancelIfUnused(key: String, entryID: UUID) {
        guard let entry = inFlight[key], entry.id == entryID, entry.waiters.isEmpty else { return }
        inFlight.removeValue(forKey: key)
        entry.task.cancel()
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

struct GFMPreviewWebView: UIViewRepresentable {
    let documentPath: String
    /// 这篇文稿的会话（`ObjectIdentifier(session)`）。换没换文稿看它，不看路径：仅路径写法改变时，
    /// 会话还是同一个，阅读位置、崩溃状态都不能重置（修复重构计划 2B）。
    let documentIdentity: ObjectIdentifier
    let markdown: String
    let revision: Int
    let workspaceRootURL: URL?
    let documentDirectoryURL: URL?
    var isICloudWorkspace: Bool = false
    /// 预览新建或换到这篇文稿时从哪一行开始。用到时才算（外壳加载好、换了文稿时），拿到的是那一刻的值：
    /// 换文稿、从编辑切到预览的那一帧，SwiftUI 的 `onChange` 还没跑，提前算好的值是上一篇或上一个状态的（修复重构计划 2B）
    let initialLine: () -> Double
    let remoteMedia: RemoteMediaPolicy
    let bodyFontSize: CGFloat
    let topContentInset: CGFloat
    let bottomContentInset: CGFloat
    /// 左右安全区（横屏刘海、iPad 浮动边栏）：预览铺满宽度，网页正文往里缩这么多。
    var leadingContentInset: CGFloat = 0
    var trailingContentInset: CGFloat = 0
    let scrollIndicatorTopInset: CGFloat
    let scrollIndicatorBottomInset: CGFloat
    let usesOLEDBlack: Bool
    let theme: AppTheme
    /// 打开链接：第二个参数指定在不在新标签页打开，nil 按设置
    let onOpenLink: (String, Bool?) -> Void
    /// 预览滚动了：最顶端对应的源码行（带小数，并排滚动用），和最先看到的那一段从哪一行开始（大纲标「当前位置」用）
    let onScrollToLine: ((_ topLine: Double, _ readingLine: Int) -> Void)?
    /// 用户开始拖动预览：并排时从这时起由预览带编辑区滚（ScrollSyncLogic，和编辑区那一头同一套规则）
    var onUserBeganScrolling: (() -> Void)?
    /// 滚动状态报给顶栏收起逻辑（ScrollChromeState）。取自网页视图自己的滚动视图，能分清按下、松手、停稳
    var onScrollChromeUpdate: ((ScrollChromeSample) -> Void)?
    var onCrashLimitReached: ((Bool) -> Void)?
    var onRegisterScrollToLineHandler: ((@escaping (Double) -> Void) -> Void)?
    var onRegisterReloadHandler: ((@escaping () -> Void) -> Void)?
    /// 问网页此刻停在源码哪一行（带小数）；还没画出这一篇时答 nil
    var onRegisterTopLineReader: ((@escaping () async -> Double?) -> Void)?
    var onRegisterView: ((@escaping () -> UIView?) -> Void)?
    /// 画好了哪一篇；重新载入、拆掉时为 nil。第二个参数是哪个网页视图。同一个网页换文稿要重新渲染，这之前还是上一篇
    var onRendered: ((_ document: ObjectIdentifier?, _ view: ObjectIdentifier) -> Void)?
    /// 开始重排时报 false，公式和图都补上了报 true
    var onTypeset: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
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

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isFindInteractionEnabled = true
        webView.isOpaque = false
        let bg = EditorPreferences.previewBackgroundColor(usesOLEDBlack: usesOLEDBlack)
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.topEdgeEffect.style = .soft
        // 右边不让安全区：横屏时滚动条贴着屏幕边，和 Safari 一样，只有正文避开刘海。
        // 系统默认会替滚动条补上安全区，要关掉；上下的安全区已经算在传进来的边距里
        webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
        webView.scrollView.verticalScrollIndicatorInsets = UIEdgeInsets(
            top: max(0, scrollIndicatorTopInset),
            left: 0,
            bottom: max(0, scrollIndicatorBottomInset),
            right: 0
        )
        webView.scrollView.bouncesZoom = false
        webView.scrollView.minimumZoomScale = 1.0
        webView.scrollView.maximumZoomScale = 1.0
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.overrideUserInterfaceStyle = theme.uiStyle
        Self.updateIndicatorStyle(of: webView)
        // 「跟随系统」时换深浅色不一定经过 updateUIView，挂在特征变化上
        webView.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (webView: WKWebView, _) in
            Self.updateIndicatorStyle(of: webView)
        }

        let coord = context.coordinator
        coord.webView = webView
        // 网页视图的滚动视图允许另设代理（WebKit 自己的代理另存一份），顶栏收起要知道按下、松手、停稳
        webView.scrollView.delegate = coord
        let registeredIdentity = documentIdentity
        onRegisterView? { [weak coord] in
            guard let coord, coord.activeDocumentIdentity == registeredIdentity else { return nil }
            return coord.webView
        }
        onRegisterScrollToLineHandler? { [weak coord] line in
            guard let coord, coord.activeDocumentIdentity == registeredIdentity else { return }
            coord.scrollToLine(line)
        }
        onRegisterReloadHandler? { [weak coord] in
            coord?.manualReloadAfterCrash()
        }
        onRegisterTopLineReader? { [weak coord] in await coord?.topLine() }
        coord.loadPreviewShell(remoteMedia: remoteMedia)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coord = context.coordinator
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

        let switchedDocument = coord.handleDocumentSwitchIfNeeded(to: documentIdentity, path: documentPath)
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
        coord.updateIfNeeded(
            documentIdentity: documentIdentity,
            markdown: markdown,
            revision: revision,
            bodyFontSize: bodyFontSize,
            topInset: topContentInset,
            bottomInset: bottomContentInset,
            leadingInset: leadingContentInset,
            trailingInset: trailingContentInset,
            usesOLEDBlack: usesOLEDBlack
        )
    }

    /// 滚动条和 Safari 一样：深色背景用白的，浅色背景用黑的。WebKit 只替不透明的网页视图按背景挑颜色，
    /// 透明的一律给黑的，在黑底上看不见；设成 `.default` 等于交还给它挑，还是黑的，所以这里要写明。
    private static func updateIndicatorStyle(of webView: WKWebView) {
        webView.scrollView.indicatorStyle = webView.traitCollection.userInterfaceStyle == .dark ? .white : .black
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        let onRendered = coordinator.parent.onRendered, view = ObjectIdentifier(coordinator)
        Task { @MainActor in onRendered?(nil, view) }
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
      // 可见区最顶端。line：那里对应的源码行（带小数）。readingLine：最先看到的那一段从哪一行开始；
      // 下一段离顶端不到 24px（标题的上边距）时，上面露出来的只是两段之间的空白，算下一段。
      function topLines() {
        const els = document.querySelectorAll('[data-line]');
        const y = window.scrollY + anchorOffset();
        let prev = null, prevLine = 0, next = null, nextLine = 0;
        for (const el of els) {
          if (el.closest && el.closest('section.footnotes')) continue;
          const line = Number(el.getAttribute('data-line'));
          if (Number.isNaN(line)) continue;
          if (topOf(el) <= y + 0.5) { prev = el; prevLine = line; }
          else { next = el; nextLine = line; break; }
        }
        const readingLine = next && topOf(next) <= y + 24 ? nextLine : prevLine;
        if (!prev) return { line: 0, readingLine };
        if (!next || nextLine === prevLine) return { line: prevLine, readingLine };
        const a = topOf(prev), b = topOf(next);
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

      let scrollRaf = 0;
      let lastY = 0;
      // 手指按上预览（或用触控板滚）时，程序滚动留下的「不回报」窗口作废：接下来是人在滚，要马上报，
      // 编辑区才能立刻跟上（编辑区那一头的程序滚动标记是同步清掉的，两边一样快）
      const userTouched = () => { document.documentElement.dataset.ignoreScrollUntil = '0'; };
      window.addEventListener('touchstart', userTouched, { passive: true, capture: true });
      window.addEventListener('wheel', userTouched, { passive: true, capture: true });
      window.addEventListener('scroll', () => {
        const until = Number(document.documentElement.dataset.ignoreScrollUntil || 0) || 0;
        if (Date.now() < until) { lastY = window.scrollY; return; }
        if (scrollRaf) return;
        scrollRaf = requestAnimationFrame(() => {
          scrollRaf = 0;
          const y = window.scrollY;
          const deltaY = y - lastY;
          lastY = y;
          post({ type: 'scroll', ...topLines(), y, deltaY, isAtTop: y <= 4 });
        });
      }, { passive: true });

      document.addEventListener('click', (event) => {
        const target = event.target && event.target.closest ? event.target.closest('a, area') : null;
        if (!target) return;
        const href = target.getAttribute('href')
          || (target.getAttributeNS && target.getAttributeNS('http://www.w3.org/1999/xlink', 'href'))
          || target.getAttribute('xlink:href');
        if (!href) return;
        event.preventDefault();
        // 页内锚点（标题、脚注）只拦默认行为：同一次点击冒泡到 document 时，页面世界的 preview.js 解析并滚动
        //（标题 id 带 user-content- 前缀，解析规则只在那边维护）。两边都滚会抢同一段平滑滚动
        if (href.startsWith('#')) return;
        post({ type: 'link', href });
      }, true);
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
        private(set) var activeDocumentPath: String
        private(set) var activeDocumentIdentity: ObjectIdentifier
        private var lastBaseURL: String = ""
        private var lastRenderedDocumentIdentity: ObjectIdentifier?
        private var lastRenderedRevision: Int = -1
        /// 第几次渲染：网页说「字换上了」时带回来，认得出是不是最新这一次
        private var renderSerial = 0
        /// 字已经换上的是第几次重排
        private var shownSerial = 0
        private var lastOLED: Bool?
        private var lastFontSize: CGFloat?
        private var lastTopInset: CGFloat?
        private var lastBottomInset: CGFloat?
        private var lastLeadingInset: CGFloat = 0
        private var lastTrailingInset: CGFloat = 0
        private var lastReportedTopLine: Double = 0
        private var lastSyncedLine: Double?
        private var renderTask: Task<Void, Never>?
        private var consecutiveCrashCount = 0
        /// 音视频占着页面上哪几块。
        private var mediaFrames: [CGRect] = []

        /// 页面上这一点（滚动视图的坐标）是不是音视频。
        func hasMedia(at point: CGPoint) -> Bool { mediaFrames.contains { $0.contains(point) } }

        var needsShellReload: Bool {
            !isPageReady && webView?.isLoading != true
        }

        init(_ parent: GFMPreviewWebView) {
            self.parent = parent
            self.activeDocumentPath = parent.documentPath
            self.activeDocumentIdentity = parent.documentIdentity
            self.lastReportedTopLine = parent.initialLine()
            self.loadedRemoteMedia = parent.remoteMedia
        }

        /// 换了文稿（会话不同）时复位上一篇留下的崩溃计数、目标同步行与滚动基线，避免串稿或熔断横幅卡死在新文稿上。
        /// 同一篇文稿只更改大小写或Unicode规范化形式时只更新路径，阅读位置和崩溃状态都不动（修复重构计划 2B）。
        func handleDocumentSwitchIfNeeded(to identity: ObjectIdentifier, path nextPath: String) -> Bool {
            activeDocumentPath = nextPath
            guard activeDocumentIdentity != identity else { return false }
            activeDocumentIdentity = identity
            lastSyncedLine = nil
            lastReportedTopLine = parent.initialLine()
            if consecutiveCrashCount > 0 {
                consecutiveCrashCount = 0
                parent.onCrashLimitReached?(false)
            }
            return true
        }

        /// 设置里换了远程媒体那一档、重载外壳前，保留当前已读行号。
        func preserveScrollLineForShellReload() {
            lastSyncedLine = lastReportedTopLine
        }

        /// 下一次 `updateIfNeeded` 当作首次渲染，滚回现在读到的那一行。
        func invalidateRenderKeepingReadingPosition() {
            lastSyncedLine = lastReportedTopLine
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
            // 可能正在更新视图，等这一轮过了再报
            Task { @MainActor in self.parent.onRendered?(nil, ObjectIdentifier(self)) }
            lastRenderedRevision = -1
            lastOLED = nil
            lastFontSize = nil
            lastTopInset = nil
            lastBottomInset = nil
            let suffix = remoteMedia == .blocked ? "" : "?\(PreviewSchemeHandler.remoteMediaQueryName)=\(remoteMedia.rawValue)"
            let url = URL(string: "\(PreviewSchemeHandler.origin)index.html\(suffix)")!
            webView?.load(URLRequest(url: url))
        }

        func manualReloadAfterCrash() {
            consecutiveCrashCount = 0
            parent.onCrashLimitReached?(false)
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

        /// 网页此刻停在源码哪一行（带小数），是 `scrollToLine` 的反算。还没画出这一篇、问不到时为 nil。
        func topLine() async -> Double? {
            guard isPageReady, let webView, lastRenderedDocumentIdentity == activeDocumentIdentity else { return nil }
            return try? await webView.callAsyncJavaScript("return MDPreview.topLine()", contentWorld: .page) as? Double
        }

        func updateIfNeeded(
            documentIdentity: ObjectIdentifier,
            markdown: String,
            revision: Int,
            bodyFontSize: CGFloat,
            topInset: CGFloat,
            bottomInset: CGFloat,
            leadingInset: CGFloat,
            trailingInset: CGFloat,
            usesOLEDBlack: Bool
        ) {
            guard isPageReady, let webView else { return }

            if lastOLED != usesOLEDBlack {
                lastOLED = usesOLEDBlack
                webView.evaluateJavaScript("MDPreview.setOLED(\(usesOLEDBlack ? "true" : "false")); 0", in: nil, in: .page, completionHandler: nil)
            }

            if lastFontSize == nil || abs((lastFontSize ?? 0) - bodyFontSize) > 0.25 {
                lastFontSize = bodyFontSize
                webView.evaluateJavaScript("MDPreview.setFontSize(\(bodyFontSize)); 0", in: nil, in: .page, completionHandler: nil)
            }

            if lastTopInset == nil
                || abs((lastTopInset ?? 0) - topInset) > 0.5
                || abs((lastBottomInset ?? 0) - bottomInset) > 0.5
                || abs(lastLeadingInset - leadingInset) > 0.5
                || abs(lastTrailingInset - trailingInset) > 0.5
            {
                lastTopInset = topInset
                lastBottomInset = bottomInset
                lastLeadingInset = leadingInset
                lastTrailingInset = trailingInset
                webView.evaluateJavaScript(
                    "MDPreview.setContentInsets(\(topInset), \(bottomInset), \(topInset), \(leadingInset), \(trailingInset)); 0",
                    in: nil,
                    in: .page,
                    completionHandler: nil
                )
            }

            if lastRenderedDocumentIdentity != documentIdentity || lastRenderedRevision != revision {
                let firstRender = (lastRenderedRevision == -1 || lastRenderedDocumentIdentity != documentIdentity)
                lastRenderedDocumentIdentity = documentIdentity
                lastRenderedRevision = revision
                let targetLine = firstRender ? (lastSyncedLine ?? parent.initialLine()) : nil
                renderMarkdown(markdown, line: targetLine)
            }
        }

        private func renderMarkdown(_ markdown: String, line: Double?) {
            guard let webView else { return }
            renderTask?.cancel()
            renderSerial += 1
            parent.onTypeset?(false)
            var options: [String: Any] = ["serial": renderSerial]
            if let line { options["line"] = line }
            renderTask = Task { @MainActor [weak self, weak webView] in
                guard !Task.isCancelled, let webView else { return }
                _ = try? await webView.callAsyncJavaScript(
                    "await MDPreview.render(markdown, options); return 0;",
                    arguments: ["markdown": markdown, "options": options],
                    in: nil,
                    contentWorld: .page
                )
                if Task.isCancelled { return }
                self?.renderTask = nil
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
            let href = url.absoluteString
            if !href.isEmpty, href != "about:blank" {
                parent.onOpenLink(href, nil)
            }
        }

        // MARK: WKUIDelegate（拦截 _blank 与长按链接预取）

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let href = navigationAction.request.url?.absoluteString, !href.isEmpty, href != "about:blank" {
                parent.onOpenLink(href, nil)
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
            completionHandler: @escaping @MainActor @Sendable (UIContextMenuConfiguration?) -> Void
        ) {
            guard let linkURL = elementInfo.linkURL else {
                completionHandler(nil)
                return
            }
            let href = linkURL.absoluteString
            // 页内 #锚点 被 WebKit 按 <base href="mdmde-asset://ws/目录/"> 解析后不弹出「打开文稿 / 拷贝内部地址」菜单
            if href.lowercased().hasPrefix(WorkspaceAssetSchemeHandler.origin),
               let hashIdx = href.firstIndex(of: "#"),
               href[..<hashIdx].hasSuffix("/")
            {
                completionHandler(nil)
                return
            }
            let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
                let openAction = UIAction(title: "打开链接", image: UIImage(systemName: "arrow.up.right.square")) { _ in
                    self?.parent.onOpenLink(href, nil)
                }
                let copyText: String
                if href.lowercased().hasPrefix(WorkspaceAssetSchemeHandler.origin) {
                    let stripped = String(href.dropFirst(WorkspaceAssetSchemeHandler.origin.count))
                    copyText = stripped.removingPercentEncoding ?? stripped
                } else {
                    copyText = href
                }
                let copyAction = UIAction(title: "拷贝链接", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = copyText
                }
                // 指向工作区里别的文稿的链接（经 <base> 解析成 mdmde-asset://）另给一种打开方式
                var children: [UIMenuElement] = [openAction]
                if href.lowercased().hasPrefix(WorkspaceAssetSchemeHandler.origin) {
                    children.append(LinkActionModule.alternateTabAction(for: href) { link, inNewTab in
                        self?.parent.onOpenLink(link, inNewTab)
                    })
                }
                children.append(copyAction)
                return UIMenu(children: children)
            }
            completionHandler(config)
        }

        // MARK: WKScriptMessageHandler（仅接收来自主框架预览外壳的消息）

        /// 等网页里刚换上的真的到了屏幕上：让它自己再画两帧。不能按固定的时间等，刚建的网页要先把整页交出来，
        /// 字换上以后还要两三百毫秒才看得见（iOS 27.3 模拟器）。
        private func reachScreen() async {
            _ = try? await webView?.callAsyncJavaScript(
                "await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))",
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
                updateIfNeeded(
                    documentIdentity: parent.documentIdentity,
                    markdown: parent.markdown,
                    revision: parent.revision,
                    bodyFontSize: parent.bodyFontSize,
                    topInset: parent.topContentInset,
                    bottomInset: parent.bottomContentInset,
                    leadingInset: parent.leadingContentInset,
                    trailingInset: parent.trailingContentInset,
                    usesOLEDBlack: parent.usesOLEDBlack
                )
            case "shown":
                guard (dict["serial"] as? NSNumber)?.intValue == renderSerial, let identity = lastRenderedDocumentIdentity else { return }
                shownSerial = renderSerial
                Task {
                    await self.reachScreen()
                    if self.webView != nil, self.lastRenderedDocumentIdentity == identity {
                        self.parent.onRendered?(identity, ObjectIdentifier(self))
                    }
                }
            case "media":
                mediaFrames = (dict["frames"] as? [[Double]] ?? []).filter { $0.count == 4 }.map {
                    CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3])
                }
            case "rendered":
                consecutiveCrashCount = 0
                parent.onCrashLimitReached?(false)
                // 换文稿时，上一篇的这一声可能刚好迟到
                let serial = renderSerial
                guard shownSerial == serial else { return }
                Task {
                    await self.reachScreen()
                    if self.webView != nil, self.renderSerial == serial { self.parent.onTypeset?(true) }
                }
            case "scroll":
                if let line = (dict["line"] as? NSNumber)?.doubleValue,
                   let readingLine = (dict["readingLine"] as? NSNumber)?.intValue {
                    lastSyncedLine = nil
                    lastReportedTopLine = line
                    parent.onScrollToLine?(line, readingLine)
                }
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

        // MARK: 网页进程被系统终止后的熔断与恢复（连续崩溃 2 次即停止自动重载）

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            cancelPendingRender()
            isPageReady = false
            lastRenderedRevision = -1
            consecutiveCrashCount += 1
            if consecutiveCrashCount >= 2 {
                parent.onCrashLimitReached?(true)
                return
            }
            lastSyncedLine = lastReportedTopLine
            loadPreviewShell(remoteMedia: parent.remoteMedia)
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
