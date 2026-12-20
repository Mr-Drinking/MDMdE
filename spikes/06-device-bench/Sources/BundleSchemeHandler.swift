// 预览页的自定义协议 mdpreview://app/路径。
// - 默认读取包里的dist/，包括预览页、脚本、样式和字体。
// - samples/下的文档与附件从包里独立的样例目录读取。
// - media/ 下的路径对应缓存目录里现场生成的测试视频。
// 按 HTTP 的规矩回应分段请求（Range）：206、Content-Range、Accept-Ranges。视频拖动靠它。
import Foundation
import UniformTypeIdentifiers
@preconcurrency import WebKit

@MainActor
final class BundleSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "mdpreview"
    static let origin = "mdpreview://app/"
    static func url(_ path: String) -> URL { URL(string: origin + path)! }

    /// 每个请求的记录，界面上显示视频的分段请求用
    struct Record {
        var path: String
        var range: String?
        var status: Int
        var bytes: Int64
        var milliseconds: Double
        /// WebKit 在送完之前叫停了这个请求（拖动视频时常见）
        var stopped: Bool
    }

    var onRequest: ((Record) -> Void)?

    private let distRoot: URL
    let samplesRoot: URL
    let mediaRoot: URL

    /// 正在处理的请求。只有还在表里的请求才能回调；WebKit 叫停之后再回调会抛异常。
    private var active: [ObjectIdentifier: CancelFlag] = [:]
    private let io = DispatchQueue(label: "scheme-handler-io", qos: .userInitiated)
    nonisolated private static let chunkSize = 512 * 1024

    override init() {
        guard let dist = Bundle.main.url(forResource: "dist", withExtension: nil) else {
            fatalError("App包里没有dist目录，请检查project.yml中的预览资源")
        }
        guard let samples = Bundle.main.url(forResource: "samples", withExtension: nil) else {
            fatalError("App包里没有samples目录，请检查project.yml中的样例资源")
        }
        distRoot = dist
        samplesRoot = samples
        mediaRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        super.init()
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let started = now()
        let id = ObjectIdentifier(task)
        let flag = CancelFlag()
        active[id] = flag

        guard let url = task.request.url, let file = resolve(url) else {
            finish(task, id: id, status: 404, url: task.request.url, path: task.request.url?.path ?? "?", range: nil, started: started)
            return
        }
        let path = url.path(percentEncoded: false)
        let rangeHeader = task.request.value(forHTTPHeaderField: "Range")
        let mime = Self.mimeType(for: file.pathExtension)

        // 读文件放在后台；对 WebKit 的每次回调都回到主线程，并且先确认请求还没被叫停。
        io.async { [weak self] in
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value
            guard let size else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.finish(task, id: id, status: 404, url: url, path: path, range: rangeHeader, started: started)
                    }
                }
                return
            }

            let range = ByteRange.parse(rangeHeader, size: size)
            var status = 200
            var start: Int64 = 0
            var length = size
            var headers = [
                "Content-Type": mime,
                "Accept-Ranges": "bytes",
                "Cache-Control": "no-cache",
            ]
            switch range {
            case .none:
                break
            case .unsatisfiable:
                headers["Content-Range"] = "bytes */\(size)"
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.finish(task, id: id, status: 416, url: url, path: path, range: rangeHeader,
                                     started: started, headers: headers)
                    }
                }
                return
            case let .bytes(first, last):
                status = 206
                start = first
                length = last - first + 1
                headers["Content-Range"] = "bytes \(first)-\(last)/\(size)"
            }
            headers["Content-Length"] = String(length)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!

            var alive = DispatchQueue.main.sync {
                MainActor.assumeIsolated { () -> Bool in
                    guard self?.active[id] != nil else { return false }
                    task.didReceive(response)
                    return true
                }
            }

            var sent: Int64 = 0
            if alive, let handle = try? FileHandle(forReadingFrom: file) {
                defer { try? handle.close() }
                try? handle.seek(toOffset: UInt64(start))
                var remaining = length
                while remaining > 0, alive, !flag.isSet {
                    let count = Int(min(remaining, Int64(Self.chunkSize)))
                    guard let chunk = try? handle.read(upToCount: count), !chunk.isEmpty else { break }
                    remaining -= Int64(chunk.count)
                    alive = DispatchQueue.main.sync {
                        MainActor.assumeIsolated { () -> Bool in
                            guard self?.active[id] != nil else { return false }
                            task.didReceive(chunk)
                            return true
                        }
                    }
                    if alive { sent += Int64(chunk.count) }
                }
            }

            let total = sent
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let stillActive = self.active.removeValue(forKey: id) != nil
                    if stillActive { task.didFinish() }
                    self.onRequest?(Record(path: path, range: rangeHeader, status: status, bytes: total,
                                           milliseconds: now() - started, stopped: !stillActive))
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        active.removeValue(forKey: ObjectIdentifier(task))?.set()
    }

    // MARK: - 内部

    private func finish(_ task: WKURLSchemeTask, id: ObjectIdentifier, status: Int, url: URL?, path: String,
                        range: String?, started: Double, headers: [String: String] = [:]) {
        guard active.removeValue(forKey: id) != nil else { return }
        let target = url ?? URL(string: Self.origin)!
        var fields = headers
        fields["Content-Length"] = "0"
        task.didReceive(HTTPURLResponse(url: target, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!)
        task.didFinish()
        onRequest?(Record(path: path, range: range, status: status, bytes: 0, milliseconds: now() - started, stopped: false))
    }

    /// 把 URL 映射到磁盘上的文件；不允许用「..」跳出目录。
    private func resolve(_ url: URL) -> URL? {
        guard url.scheme == Self.scheme, url.host() == "app" else { return nil }
        let parts = url.path(percentEncoded: false).split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else { return nil }
        if parts[0] == "samples" || parts[0] == "media" {
            guard parts.count > 1 else { return nil }
            let root = parts[0] == "samples" ? samplesRoot : mediaRoot
            return root.appending(path: parts.dropFirst().joined(separator: "/"))
        }
        return distRoot.appending(path: parts.joined(separator: "/"))
    }

    private static let knownTypes: [String: String] = [
        "html": "text/html; charset=utf-8",
        "js": "text/javascript; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "md": "text/markdown; charset=utf-8",
        "json": "application/json; charset=utf-8",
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

    static func mimeType(for pathExtension: String) -> String {
        let ext = pathExtension.lowercased()
        if let known = knownTypes[ext] { return known }
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }
}

/// 后台读文件的循环据此提前停下。
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}

/// 只处理单段的 Range（音视频播放器只发单段）。多段时按整份文件回应，这是 HTTP 允许的。
enum ByteRange: Equatable {
    case none
    case unsatisfiable
    case bytes(Int64, Int64)

    static func parse(_ header: String?, size: Int64) -> ByteRange {
        guard let header, header.hasPrefix("bytes=") else { return .none }
        let spec = header.dropFirst("bytes=".count).trimmingCharacters(in: .whitespaces)
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { return .none }
        let left = spec[..<dash].trimmingCharacters(in: .whitespaces)
        let right = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        guard size > 0 else { return .unsatisfiable }
        if left.isEmpty {
            // bytes=-500：最后 500 个字节
            guard let suffix = Int64(right), suffix > 0 else { return .unsatisfiable }
            return .bytes(max(0, size - suffix), size - 1)
        }
        guard let first = Int64(left), first < size else { return .unsatisfiable }
        if right.isEmpty { return .bytes(first, size - 1) }
        guard let last = Int64(right), last >= first else { return .unsatisfiable }
        return .bytes(first, min(last, size - 1))
    }
}
