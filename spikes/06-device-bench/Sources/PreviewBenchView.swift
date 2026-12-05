// 预览页的界面：左边（窄屏时下边）是操作和数字，右边（窄屏时上边）是预览页本身。
import SwiftUI
import UIKit

struct PreviewBenchView: View {
    @Bindable var bench: PreviewBench

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 700 {
                HStack(spacing: 0) {
                    panel.frame(width: min(460, geometry.size.width * 0.46))
                    Divider()
                    WebContainer(view: bench.container)
                }
            } else {
                VStack(spacing: 0) {
                    WebContainer(view: bench.container).frame(height: geometry.size.height * 0.42)
                    Divider()
                    panel
                }
            }
        }
    }

    private var panel: some View {
        List {
            Section {
                Text(bench.status).font(.callout)
                Button {
                    Task { await bench.runAll() }
                } label: {
                    Label("全部运行（约一分钟，别切换标签页）", systemImage: "play.fill")
                }
                .disabled(bench.busy)
                Button {
                    UIPasteboard.general.string = bench.reportText()
                } label: {
                    Label("复制结果", systemImage: "doc.on.doc")
                }
                Text(DeviceInfo.summary).font(.caption).foregroundStyle(.secondary)
            }

            Section("单项") {
                Toggle("预览页关闭 JIT（对照组）", isOn: Binding(
                    get: { bench.jitDisabled },
                    set: { bench.setJITDisabled($0) }))
                    .disabled(bench.busy)
                Menu {
                    Button("全特性样例") { single("显示样例") { try await bench.show(.kitchenSink) } }
                    Button("10 万字长文") { single("显示长文") { try await bench.show(.long) } }
                    Button("视频页（可以手动拖动）") { single("显示视频页") { try await bench.showVideoPage() } }
                } label: {
                    Label("只显示，不计时", systemImage: "eye")
                }
                .disabled(bench.busy)
                Button("渲染计时（当前配置）") {
                    single("渲染计时") {
                        try await bench.benchmark(.kitchenSink)
                        try await bench.benchmark(.long)
                    }
                }
                Button("JIT 判断") { single("JIT 判断") { try await bench.runJITProbe() } }
                Button("视频自动拖动") { single("视频") { try await bench.runVideoTest() } }
                Button("滚动同步") { single("滚动同步") { try await bench.runScrollSyncTest() } }
                Button("中文斜体检查") { single("中文斜体") { try await bench.checkItalics() } }
                Button("模拟终止（只清空页面，走恢复流程）") { single("模拟终止") { try await bench.simulateTermination() } }
                Button("真的终止（耗尽网页进程的内存）", role: .destructive) {
                    single("真的终止") { try await bench.realTermination() }
                }
            }
            .disabled(bench.busy)

            if !bench.renders.isEmpty {
                Section("渲染耗时") {
                    ForEach(bench.renders) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(record.sample) · \(record.configuration)").font(.headline)
                            Text("页面就绪 \(Format.ms(record.pageReadyMs))").font(.caption)
                            row("首次：生成 HTML", Format.ms(record.cold.htmlMs))
                            if record.cold.diagrams > 0 {
                                row("首次：Mermaid \(record.cold.diagrams) 张图（含载入脚本）", Format.ms(record.cold.mermaidMs))
                            }
                            row("之后 \(record.warm.count) 次：生成 HTML", Format.list(record.warm.map(\.htmlMs)))
                            if record.cold.diagrams > 0 {
                                row("之后 \(record.warm.count) 次：Mermaid", Format.list(record.warm.map(\.mermaidMs)))
                            }
                            row("端到端（含排版到下一帧）", "首次 \(Format.ms(record.cold.wallMs))，之后 \(Format.ms(Format.median(record.warm.map(\.wallMs))))")
                        }
                    }
                }
            }

            if !bench.jitRows.isEmpty || !bench.jitVerdict.isEmpty {
                Section("JIT 判断") {
                    ForEach(bench.jitRows) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            row(item.environment, item.result.map { Format.ms($0.total) } ?? "出错")
                            if let result = item.result {
                                Text(result.kernels.map { "\($0.name) \(Format.ms($0.ms))" }.joined(separator: "，"))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            if let error = item.error { Text(error).font(.caption).foregroundStyle(.red) }
                        }
                    }
                    if !bench.jitVerdict.isEmpty { Text(bench.jitVerdict).font(.callout) }
                }
            }

            if !bench.italics.isEmpty {
                Section("中文不做斜体") {
                    ForEach(bench.italics) { item in
                        HStack {
                            Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(item.passed ? .green : .red)
                            Text(item.label)
                            Spacer()
                            Text(item.identical ? "没有变斜" : "变斜了").foregroundStyle(.secondary)
                        }
                    }
                    if !bench.italicsNote.isEmpty { Text(bench.italicsNote).font(.caption) }
                }
            }

            Section("视频与分段请求") {
                row("测试视频", bench.video.status + (bench.video.fileSize > 0 ? "，\(Format.mb(UInt64(bench.video.fileSize)))" : ""))
                if let ms = bench.video.metadataMs { row("取得元数据", Format.ms(ms)) }
                ForEach(bench.video.seeks) { seek in
                    row(String(format: "拖到 %.2f 秒", seek.target),
                        String(format: "落在 %.2f 秒，%@", seek.actual, Format.ms(seek.ms)))
                }
                if !bench.video.played.isEmpty { Text(bench.video.played).font(.caption) }
                row("视频请求", "\(bench.video.requests) 个，带 Range \(bench.video.rangeRequests) 个，叫停 \(bench.video.stopped) 个")
                ForEach(Array(bench.video.recent.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
                if !bench.video.verdict.isEmpty { Text(bench.video.verdict).font(.callout) }
            }

            if let sync = bench.scrollSync {
                Section("滚动同步（编辑器驱动预览）") {
                    ForEach(Array(sync.jumps.enumerated()), id: \.offset) { _, jump in
                        row(String(format: "跳到第 %.2f 行", jump.target), PreviewBench.describe(jump.settle))
                    }
                    if let follow = sync.follow {
                        row("连续跟随：途中最大偏差", String(format: "%.1f 行", sync.followMaxDeviation))
                        row("连续跟随：最后一次", PreviewBench.describe(follow))
                        row("结束后回传的滚动消息", "\(sync.strayMessages) 条")
                    }
                }
            }

            Section("网页进程终止") {
                row("当前顶部行（页面回传）", String(format: "%.2f", bench.lastTopLine))
                if bench.hogMB > 0 { row("网页进程已申请", "\(Int(bench.hogMB)) MB") }
                ForEach(bench.terminations) { item in
                    Text(PreviewBench.describe(item)).font(.caption)
                }
            }

            if !bench.errors.isEmpty {
                Section("出错") {
                    ForEach(Array(bench.errors.enumerated()), id: \.offset) { _, error in
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func single(_ name: String, _ body: @escaping () async throws -> Void) {
        Task { await bench.runSingle(name, body) }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).font(.subheadline)
            Spacer(minLength: 12)
            Text(value).font(.subheadline.monospacedDigit()).multilineTextAlignment(.trailing)
        }
    }
}

/// 把模型持有的 UIView 放进 SwiftUI。网页视图的增删由模型直接管理。
struct WebContainer: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
