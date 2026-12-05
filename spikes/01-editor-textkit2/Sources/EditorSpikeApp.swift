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
        // samples 文件夹整体打进了 App 包（见 project.yml）
        let url = Bundle.main.url(forResource: sample, withExtension: "md", subdirectory: "samples")
        let text = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "# 没有找到样例文件 \(sample).md\n"
        controller.load(text: text)
    }
}
