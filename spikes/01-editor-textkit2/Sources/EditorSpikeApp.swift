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
    @State private var showsLineNumbers = false
    @State private var lineHeight = SemanticStyle().lineHeightMultiple
    @State private var sample = "gfm-kitchen-sink"

    private let samples: [(file: String, title: String)] = [
        ("gfm-kitchen-sink", "全特性样例"),
        ("long-100k", "10 万字长文"),
        (EditorView.longParagraphSample, "超长段落"),
        ("cjk-emphasis-cases", "CJK 强调用例"),
    ]

    var body: some View {
        NavigationStack {
            EditorView(showsLineNumbers: showsLineNumbers, lineHeight: lineHeight, sample: sample)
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
                    }
                }
        }
    }
}

struct EditorView: UIViewControllerRepresentable {
    var showsLineNumbers: Bool
    var lineHeight: Double
    var sample: String

    final class Coordinator { var loaded: String? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> MarkdownTextViewController {
        MarkdownTextViewController()
    }

    func updateUIViewController(_ controller: MarkdownTextViewController, context: Context) {
        controller.showsLineNumbers = showsLineNumbers
        controller.lineHeightMultiple = lineHeight
        guard context.coordinator.loaded != sample else { return }
        context.coordinator.loaded = sample
        let text = sample == Self.longParagraphSample
            ? Self.makeLongParagraphSample()
            : Self.loadSample(sample) ?? "# 没有找到样例文件 \(sample).md\n"
        controller.load(text: text)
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
