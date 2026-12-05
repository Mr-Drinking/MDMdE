// 实验 04 的测试 App：逐个克隆几个公开仓库，显示进度、耗时和结果。
// 启动参数 -autorun 会在启动后自动跑完全部用例，-exit 让它跑完就退出（命令行验证用），
// 每条结果同时以「CLONETEST 」开头写到标准错误。
import SwiftUI

@main
struct CloneTestApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

/// 一个克隆用例
struct CloneCase: Identifiable, Sendable {
    let id: String
    let title: String
    let url: String
    /// 需要认证的地址：预期失败，用来看凭据回调有没有被调用
    let expectsAuthentication: Bool
}

let cloneCases: [CloneCase] = [
    CloneCase(id: "github-small", title: "GitHub · 小仓库",
              url: "https://github.com/libgit2/TestGitRepository", expectsAuthentication: false),
    CloneCase(id: "github-gitignore", title: "GitHub · gitignore",
              url: "https://github.com/github/gitignore", expectsAuthentication: false),
    CloneCase(id: "gitee-gitignore", title: "Gitee · gitignore 镜像",
              url: "https://gitee.com/mirrors/gitignore", expectsAuthentication: false),
    CloneCase(id: "github-auth", title: "GitHub · 需要认证",
              url: "https://github.com/libgit2/nonexistent-repository-for-auth-test", expectsAuthentication: true),
    CloneCase(id: "gitee-auth", title: "Gitee · 需要认证",
              url: "https://gitee.com/mirrors/nonexistent-repository-for-auth-test", expectsAuthentication: true),
]

enum CaseState {
    case waiting
    case running(CloneSnapshot)
    case passed(String)
    case failed(String)
}

@MainActor @Observable
final class CloneRunner {
    var states: [String: CaseState] = [:]
    var isRunning = false

    let header = "libgit2 \(LibGit2.version)　" + LibGit2.features.joined(separator: "　")

    init() {
        report(header)
    }

    func runAll(thenExit: Bool = false) async {
        guard !isRunning else { return }
        isRunning = true
        for item in cloneCases { await run(item) }
        isRunning = false
        report("全部完成")
        if thenExit { exit(0) }
    }

    func runOne(_ item: CloneCase) async {
        guard !isRunning else { return }
        isRunning = true
        await run(item)
        isRunning = false
    }

    private func run(_ item: CloneCase) async {
        let session = CloneSession()
        let directory = URL.cachesDirectory.appending(path: "clone-test/\(item.id)")
        states[item.id] = .running(CloneSnapshot())

        // 克隆在后台线程上阻塞进行，这里每 0.1 秒把进度搬到界面上
        let poller = Task { @MainActor in
            while !Task.isCancelled {
                self.states[item.id] = .running(session.current)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let result = await Task.detached(priority: .userInitiated) { () -> Result<CloneOutcome, GitError> in
            do {
                return .success(try LibGit2.clone(item.url, into: directory, session: session))
            } catch let error as GitError {
                return .failure(error)
            } catch {
                return .failure(GitError(code: -1, klass: 0, message: "\(error)"))
            }
        }.value
        poller.cancel()

        let snapshot = session.current
        let certificates = snapshot.certificateChecks.isEmpty
            ? "证书回调没有被调用" : snapshot.certificateChecks.joined(separator: "；")
        switch result {
        case .success(let outcome):
            let text = "成功，\(format(outcome.seconds)) 秒；\(outcome.snapshot.receivedObjects) 个对象，"
                + "下载 \(bytes(outcome.snapshot.receivedBytes))；\(outcome.commitCount) 个提交，"
                + "\(outcome.fileCount) 个文件，占用 \(bytes(outcome.diskBytes))；HEAD \(outcome.headCommit)；"
                + "服务器最后一条消息「\(outcome.snapshot.serverMessage)」；\(certificates)"
            states[item.id] = item.expectsAuthentication ? .failed("预期要认证，却成功了：" + text) : .passed(text)
            report("\(item.title)：\(text)")
        case .failure(let error):
            if item.expectsAuthentication, !snapshot.credentialRequests.isEmpty {
                let text = "凭据回调被调用 \(snapshot.credentialRequests.count) 次："
                    + snapshot.credentialRequests.joined(separator: "；") + "；随后 \(error)；\(certificates)"
                states[item.id] = .passed(text)
                report("\(item.title)：符合预期，\(text)")
            } else {
                let text = "\(error)；凭据回调 \(snapshot.credentialRequests.count) 次；\(certificates)"
                states[item.id] = .failed(text)
                report("\(item.title)：失败，\(text)")
            }
        }
    }

    private func report(_ line: String) {
        FileHandle.standardError.write(Data("CLONETEST \(line)\n".utf8))
    }
}

func format(_ seconds: Double) -> String { String(format: "%.2f", seconds) }

private let byteFormatter: ByteCountFormatter = {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowsNonnumericFormatting = false  // 0 显示成「0 KB」而不是「Zero KB」
    return formatter
}()

func bytes(_ count: Int) -> String {
    byteFormatter.string(fromByteCount: Int64(count))
}

struct ContentView: View {
    @State private var runner = CloneRunner()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(runner.header)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("用例") {
                    ForEach(cloneCases) { item in
                        CaseRow(item: item, state: runner.states[item.id] ?? .waiting) {
                            Task { await runner.runOne(item) }
                        }
                        .disabled(runner.isRunning)
                    }
                }
            }
            .navigationTitle("libgit2 克隆测试")
            .toolbar {
                Button("全部运行") { Task { await runner.runAll() } }
                    .disabled(runner.isRunning)
            }
        }
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-autorun") {
                await runner.runAll(thenExit: arguments.contains("-exit"))
            }
        }
    }
}

struct CaseRow: View {
    let item: CloneCase
    let state: CaseState
    let run: () -> Void

    var body: some View {
        Button(action: run) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.title).font(.headline)
                    Spacer()
                    badge
                }
                Text(item.url).font(.caption).foregroundStyle(.secondary)
                detail.font(.caption)
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var badge: some View {
        switch state {
        case .waiting: Text("未运行").foregroundStyle(.secondary)
        case .running: ProgressView()
        case .passed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    @ViewBuilder private var detail: some View {
        switch state {
        case .waiting:
            EmptyView()
        case .running(let s):
            Text("对象 \(s.receivedObjects)/\(s.totalObjects)，增量 \(s.indexedDeltas)/\(s.totalDeltas)，"
                 + "\(bytes(s.receivedBytes))\n\(s.serverMessage)")
        case .passed(let text):
            Text(text)
        case .failed(let text):
            Text(text).foregroundStyle(.red)
        }
    }
}
