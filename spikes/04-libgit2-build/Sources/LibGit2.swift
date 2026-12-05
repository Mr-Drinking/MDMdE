// 实验 04：在 Swift 里调用 libgit2 的最小封装，只为验证 HTTPS 克隆和几个回调能不能用。
// 正式工程要另写完整的封装（凭据、取消、后台任务、隔离），这里不是范例。
import Foundation
import Clibgit2

/// libgit2 返回的错误
struct GitError: Error, CustomStringConvertible {
    let code: Int32
    let klass: Int32
    let message: String

    var description: String { "错误 \(code)（类别 \(klass)）：\(message)" }

    /// 取 libgit2 在当前线程上记下的最后一个错误
    static func last(_ code: Int32) -> GitError {
        if let error = git_error_last(), let message = error.pointee.message {
            return GitError(code: code, klass: error.pointee.klass, message: String(cString: message))
        }
        return GitError(code: code, klass: 0, message: "libgit2 没有给出说明")
    }
}

/// 克隆过程中由 C 回调写入的状态。回调在克隆所在的后台线程上调用，界面在主线程上读，所以加锁。
struct CloneSnapshot {
    var receivedObjects = 0
    var totalObjects = 0
    var indexedDeltas = 0
    var totalDeltas = 0
    var receivedBytes = 0
    /// 服务器经边带发来的最后一行进度，例如「Counting objects: 100% (5/5)」
    var serverMessage = ""
    /// 凭据回调每次被调用时给出的地址和允许的凭据类型
    var credentialRequests: [String] = []
    /// 证书校验回调里系统给出的结论：1 是通过
    var certificateChecks: [String] = []
}

final class CloneSession: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot = CloneSnapshot()

    var current: CloneSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    func update(_ body: (inout CloneSnapshot) -> Void) {
        lock.lock()
        body(&snapshot)
        lock.unlock()
    }

    /// 给 C 回调用的 payload 指针。调用方要保证克隆期间 session 一直活着。
    var payload: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    static func from(_ payload: UnsafeMutableRawPointer?) -> CloneSession? {
        guard let payload else { return nil }
        return Unmanaged<CloneSession>.fromOpaque(payload).takeUnretainedValue()
    }
}

/// 一次成功克隆的结果
struct CloneOutcome {
    var seconds: Double
    var snapshot: CloneSnapshot
    var headCommit: String
    var commitCount: Int
    var fileCount: Int
    /// 工作树和 .git 合计占用的字节数
    var diskBytes: Int
}

enum LibGit2 {
    /// 全局初始化，只做一次
    private static let setUp: Void = { _ = git_libgit2_init() }()

    static var version: String {
        _ = setUp
        var major: Int32 = 0, minor: Int32 = 0, rev: Int32 = 0
        git_libgit2_version(&major, &minor, &rev)
        return "\(major).\(minor).\(rev)"
    }

    /// 编进来的功能和各自的后端，例如「HTTPS：securetransport」
    static var features: [String] {
        _ = setUp
        let names: [(git_feature_t, String)] = [
            (GIT_FEATURE_HTTPS, "HTTPS"), (GIT_FEATURE_SSH, "SSH"), (GIT_FEATURE_THREADS, "线程"),
            (GIT_FEATURE_HTTP_PARSER, "HTTP 解析"), (GIT_FEATURE_REGEX, "正则"), (GIT_FEATURE_I18N, "编码转换"),
            (GIT_FEATURE_AUTH_NTLM, "NTLM"), (GIT_FEATURE_AUTH_NEGOTIATE, "Negotiate"),
            (GIT_FEATURE_COMPRESSION, "压缩"), (GIT_FEATURE_SHA1, "SHA1"),
        ]
        let mask = UInt32(bitPattern: git_libgit2_features())
        return names.map { feature, name in
            guard mask & feature.rawValue != 0 else { return "\(name)：无" }
            guard let backend = git_libgit2_feature_backend(feature) else { return "\(name)：有" }
            return "\(name)：\(String(cString: backend))"
        }
    }

    /// 用 HTTPS 克隆到 directory（先删掉旧的）。阻塞调用，要放在后台线程上。
    static func clone(_ url: String, into directory: URL, session: CloneSession) throws -> CloneOutcome {
        _ = setUp
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(
            at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)

        var options = git_clone_options()
        git_clone_options_init(&options, UInt32(GIT_CLONE_OPTIONS_VERSION))
        options.fetch_opts.callbacks.payload = session.payload

        // 下载与建索引的进度
        options.fetch_opts.callbacks.transfer_progress = { stats, payload in
            guard let stats, let session = CloneSession.from(payload) else { return 0 }
            let s = stats.pointee
            session.update {
                $0.receivedObjects = Int(s.received_objects)
                $0.totalObjects = Int(s.total_objects)
                $0.indexedDeltas = Int(s.indexed_deltas)
                $0.totalDeltas = Int(s.total_deltas)
                $0.receivedBytes = Int(s.received_bytes)
            }
            return 0
        }

        // 服务器的进度消息。服务器用 \r 刷新同一行，只留最后一段非空的
        options.fetch_opts.callbacks.sideband_progress = { text, length, payload in
            guard let text, length > 0, let session = CloneSession.from(payload) else { return 0 }
            let chunk = String(decoding: UnsafeRawBufferPointer(start: text, count: Int(length)), as: UTF8.self)
            let lines = chunk.split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            if let line = lines.last.map(String.init), !line.isEmpty {
                session.update { $0.serverMessage = line }
            }
            return 0
        }

        // 凭据：实验里不交出任何凭据，只记下被调用了，再返回 GIT_EUSER 终止克隆。
        // 正式工程在这里交出令牌（git_credential_userpass_plaintext_new）。
        options.fetch_opts.callbacks.credentials = { _, url, _, allowedTypes, payload in
            let address = url.map { String(cString: $0) } ?? "未知地址"
            CloneSession.from(payload)?.update {
                $0.credentialRequests.append("\(address)（允许的类型 \(allowedTypes)）")
            }
            return GIT_EUSER.rawValue
        }

        // 证书：只记下系统的校验结论，不改变它。返回 GIT_PASSTHROUGH，由 libgit2 照 valid 处理
        options.fetch_opts.callbacks.certificate_check = { _, valid, host, payload in
            let name = host.map { String(cString: $0) } ?? "未知主机"
            CloneSession.from(payload)?.update {
                $0.certificateChecks.append("\(name)：\(valid == 1 ? "系统校验通过" : "系统校验未通过")")
            }
            return GIT_PASSTHROUGH.rawValue
        }

        let clock = ContinuousClock()
        let start = clock.now
        var repository: OpaquePointer?
        let code = git_clone(&repository, url, directory.path, &options)
        let elapsed = clock.now - start
        guard code == 0, let repository else { throw GitError.last(code) }
        defer { git_repository_free(repository) }

        // HEAD 指向的提交
        var head = git_oid()
        var headCommit = "未知"
        if git_reference_name_to_id(&head, repository, "HEAD") == 0, let hex = git_oid_tostr_s(&head) {
            headCommit = String(String(cString: hex).prefix(12))
        }

        // 从 HEAD 往回数提交
        var commitCount = 0
        var walk: OpaquePointer?
        if git_revwalk_new(&walk, repository) == 0 {
            defer { git_revwalk_free(walk) }
            if git_revwalk_push_head(walk) == 0 {
                var oid = git_oid()
                while git_revwalk_next(&oid, walk) == 0 { commitCount += 1 }
            }
        }

        // 检出的文件数
        var fileCount = 0
        var index: OpaquePointer?
        if git_repository_index(&index, repository) == 0 {
            fileCount = git_index_entrycount(index)
            git_index_free(index)
        }

        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return CloneOutcome(
            seconds: seconds, snapshot: session.current, headCommit: headCommit,
            commitCount: commitCount, fileCount: fileCount, diskBytes: diskUsage(of: directory))
    }

    private static func diskUsage(of directory: URL) -> Int {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let items = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else { return 0 }
        var total = 0
        for case let url as URL in items {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += values.totalFileAllocatedSize ?? 0
        }
        return total
    }
}
