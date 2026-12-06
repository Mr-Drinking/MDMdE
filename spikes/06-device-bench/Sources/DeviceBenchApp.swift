// 真机复核宿主：在 iPad / iPhone 上复核实验 02（预览管线）和实验 03（链接语言服务），数字直接显示在界面上。
// 启动参数 -autorun preview | language | all 可以自动跑一遍（命令行和模拟器上用），结果写进「文稿」目录。
import SwiftUI

@main
struct DeviceBenchApp: App {
    @State private var preview = PreviewBench()
    @State private var language = LanguageServiceBench()
    @State private var tab = "preview"

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                Tab("预览", systemImage: "doc.richtext", value: "preview") {
                    PreviewBenchView(bench: preview)
                }
                Tab("语言服务", systemImage: "link", value: "language") {
                    LanguageServiceBenchView(bench: language)
                }
            }
            .task { await autorun() }
        }
    }

    /// 命令行自动运行：先跑预览（网页要在屏幕上才不被降低优先级），再切到语言服务。
    private func autorun() async {
        let defaults = UserDefaults.standard
        guard let what = defaults.string(forKey: "autorun") else { return }
        // 启动参数在 UserDefaults 里是字符串，integer(forKey:) 会转换
        if defaults.integer(forKey: "noteCount") > 0 { language.noteCount = defaults.integer(forKey: "noteCount") }
        if defaults.string(forKey: "workspace") == "memory" { language.mode = .memory }
        try? await Task.sleep(for: .seconds(1))
        // 单项：-autorun preview:simulate | real | video | scroll | jit | italics | render
        if what.hasPrefix("preview:") {
            tab = "preview"
            switch what.dropFirst("preview:".count) {
            case "simulate": await preview.runSingle("模拟终止") { try await preview.simulateTermination() }
            case "real": await preview.runSingle("真的终止") { try await preview.realTermination() }
            case "video": await preview.runSingle("视频") { try await preview.runVideoTest() }
            case "jit": await preview.runSingle("JIT 判断") { try await preview.runJITProbe() }
            case "italics": await preview.runSingle("中文斜体") { try await preview.checkItalics() }
            case "scroll": await preview.runSingle("滚动同步") { try await preview.runScrollSyncTest() }
            case "render":
                await preview.runSingle("渲染计时") {
                    try await preview.benchmark(.kitchenSink)
                    try await preview.benchmark(.long)
                }
            default: break
            }
        }
        if what == "preview" || what == "all" {
            tab = "preview"
            await preview.runAll()
        }
        if what == "language" || what == "all" {
            tab = "language"
            await language.run()
            if defaults.bool(forKey: "bothWorkspaces") {
                language.mode = language.mode == .disk ? .memory : .disk
                await language.run()
            }
        }
        ResultStore.write("autorun 完成：\(what)\n", name: "autorun-done.txt")
    }
}
