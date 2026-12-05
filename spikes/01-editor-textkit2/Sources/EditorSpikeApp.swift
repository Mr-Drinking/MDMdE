// 编辑器内核原型的外壳。
import SwiftUI
import MarkdownCore

@main
struct EditorSpikeApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    // 初值可以用启动参数预设（-spikeLineNumbers YES、-spikeSample experiments），见 SpikeExperiments.swift
    @State private var showsLineNumbers = UserDefaults.standard.bool(forKey: "spikeLineNumbers")
    @State private var lineHeight = SemanticStyle().lineHeightMultiple
    @State private var sample = UserDefaults.standard.string(forKey: "spikeSample") ?? "gfm-kitchen-sink"
    // 实验用（第 11、14、16 题）
    @State private var options = SpikeOptions.launchDefaults
    @State private var readOnly = UserDefaults.standard.bool(forKey: "spikeReadOnly")
    @State private var probeRequests = 0
    @AppStorage("spikeLinkPrimaryNil") private var linkPrimaryNil = false

    private let samples: [(file: String, title: String)] = [
        ("gfm-kitchen-sink", "全特性样例"),
        ("long-100k", "10 万字长文"),
        (EditorView.longParagraphSample, "超长段落"),
        ("cjk-emphasis-cases", "CJK 强调用例"),
        (ExperimentSample.name, "实验用例"),
    ]

    var body: some View {
        NavigationStack {
            EditorView(showsLineNumbers: showsLineNumbers, lineHeight: lineHeight, sample: sample,
                       options: options, readOnly: readOnly, probeRequests: probeRequests)
                .ignoresSafeArea(.container, edges: .bottom)
                .navigationTitle(samples.first { $0.file == sample }?.title ?? sample)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Toggle("行号", systemImage: "list.number", isOn: $showsLineNumbers)
                        // 实验用：在真机上与「备忘录」并排对照，挑一个行高
                        Menu("行高", systemImage: "arrow.up.and.down") {
                            Picker("行高", selection: $lineHeight) {
                                ForEach(SemanticStyle.lineHeightChoices, id: \.self) { value in
                                    Text(String(format: "%.1f 倍", value)).tag(value)
                                }
                            }
                        }
                        Menu("样例", systemImage: "doc.text") {
                            ForEach(samples, id: \.file) { item in
                                Button(item.title) { sample = item.file }
                            }
                        }
                        // 实验 01 第 11、14、16 题的临时开关，结论见 docs/decisions.md
                        Menu("实验", systemImage: "flask") {
                            Picker("第 14 题：链接属性", selection: $options.linkMode) {
                                ForEach(LinkAttributeMode.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            Toggle("第 14 题：不可编辑（对照）", isOn: $readOnly)
                            Toggle("第 14 题：点按链接不执行默认动作", isOn: $linkPrimaryNil)
                            Picker("第 11 题：汉字回退", selection: $options.cjkFallback) {
                                ForEach(CJKFallback.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                            Button("第 10、11、15 题：记录字形与位置") { probeRequests += 1 }
                            Button("第 16 题：记录剪贴板") { PasteboardProbe.dump(reason: "手动") }
                        }
                    }
                }
        }
    }
}

struct EditorView: UIViewControllerRepresentable {
    var showsLineNumbers: Bool
    var lineHeight: Double
    var sample: String
    var options = SpikeOptions()
    var readOnly = false
    var probeRequests = 0

    final class Coordinator {
        var loaded: String?
        var probeRequests = 0
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> MarkdownTextViewController {
        MarkdownTextViewController()
    }

    func updateUIViewController(_ controller: MarkdownTextViewController, context: Context) {
        controller.showsLineNumbers = showsLineNumbers
        controller.lineHeightMultiple = lineHeight
        controller.options = options
        controller.isReadOnly = readOnly
        if context.coordinator.loaded != sample {
            context.coordinator.loaded = sample
            let text = switch sample {
            case Self.longParagraphSample: Self.makeLongParagraphSample()
            case ExperimentSample.name: ExperimentSample.text
            default: Self.loadSample(sample) ?? "# 没有找到样例文件 \(sample).md\n"
            }
            controller.load(text: text)
            // 实验：打开「实验用例」后自动记一次字形，排版完成之后再量；启动参数 -spikeSelect 给了文字就选中它（第 6 题）。
            // 只对实验用例做：记录时要让测量的段落排好版，长文里这会动到视口外的排版，影响别的题的手感。
            if sample == ExperimentSample.name {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    controller.logGlyphProbe(reason: "打开「\(sample)」")
                    if let needle = UserDefaults.standard.string(forKey: "spikeSelect") { controller.selectFirst(needle) }
                }
            }
        }
        if context.coordinator.probeRequests != probeRequests {
            context.coordinator.probeRequests = probeRequests
            controller.logGlyphProbe(reason: "手动")
        }
    }

    // samples 文件夹整体打进了 App 包（见 project.yml）
    private static func loadSample(_ name: String) -> String? {
        let url = Bundle.main.url(forResource: name, withExtension: "md", subdirectory: "samples")
        return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// 第 9 题用的样例：样例文件里没有几千字的段落，这里把「10 万字长文」的正文行连成一段，前后各留几段普通文字。
    /// 在 App 里现场生成，不改 samples 文件夹（别的实验也用那些样例）。
    static let longParagraphSample = "long-paragraph"

    private static func makeLongParagraphSample(length: Int = 6000) -> String {
        guard let source = loadSample("long-100k") else { return "# 没有找到样例文件 long-100k.md\n" }
        var prose: [Substring] = []
        var inFence = false
        for line in source.split(separator: "\n") {
            if line.hasPrefix("```") { inFence.toggle(); continue }
            // 只要正文：跳过代码块里的行、YAML 头、标题、列表、引用、表格
            guard !inFence, let first = line.first, !"#->|".contains(first), !line.hasPrefix("title:") else { continue }
            prose.append(line)
        }
        var paragraph = ""
        for line in prose where paragraph.count < length { paragraph += line }
        let before = prose.prefix(2).joined(separator: "\n\n")
        let after = prose.dropFirst(2).prefix(3).joined(separator: "\n\n")
        return "# 超长段落\n\n" + before + "\n\n"
            + "## 下面这一段有 \(paragraph.count) 字\n\n" + paragraph + "\n\n"
            + "## 后面是普通段落\n\n" + after + "\n"
    }
}
