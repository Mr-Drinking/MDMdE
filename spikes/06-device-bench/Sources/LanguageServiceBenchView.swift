// 链接语言服务的界面：设置、各步骤耗时、内存、实验 03 的对照数字。
import SwiftUI
import UIKit

struct LanguageServiceBenchView: View {
    @Bindable var bench: LanguageServiceBench

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("笔记数量", selection: $bench.noteCount) {
                        ForEach([100, 1000, 5000], id: \.self) { Text("\($0) 篇").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("工作区", selection: $bench.mode) {
                        ForEach(LanguageServiceBench.Mode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Button {
                        Task { await bench.run() }
                    } label: {
                        Label("运行", systemImage: "play.fill")
                    }
                    .disabled(bench.running)
                    Text(bench.status).font(.callout)
                } footer: {
                    Text("磁盘：在缓存目录写出笔记，由实验 03 的 Swift 宿主读文件，是 App 里真正会走的路径。"
                        + "内存：在 JSContext 里运行实验 03 的 make-workspace.js，只量 JavaScriptCore 本身，可与下面的对照数字直接比较。")
                }

                if !bench.rows.isEmpty {
                    Section(bench.lastRunDescription) {
                        ForEach(bench.rows) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .firstTextBaseline) {
                                    if let ok = row.ok {
                                        Image(systemName: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                            .foregroundStyle(ok ? .green : .red)
                                    }
                                    Text(row.name)
                                    Spacer(minLength: 12)
                                    Text(Format.ms(row.ms)).monospacedDigit()
                                }
                                let memory = [row.footprintAfter.map { "之后 \(Format.mb($0))" },
                                              row.peakDuring.map { "期间最高 \(Format.mb($0))" }]
                                    .compactMap { $0 }.joined(separator: "，")
                                if !row.detail.isEmpty || !memory.isEmpty {
                                    Text([row.detail, memory].filter { !$0.isEmpty }.joined(separator: "；"))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if !bench.memory.isEmpty {
                    Section("内存（App 进程的 phys_footprint）") {
                        ForEach(Array(bench.memory.enumerated()), id: \.offset) { _, item in
                            HStack {
                                Text(item.label)
                                Spacer()
                                Text(item.value).monospacedDigit()
                            }
                        }
                    }
                }

                Section {
                    ForEach(LanguageServiceBench.reference, id: \.0) { item in
                        HStack {
                            Text(item.0)
                            Spacer()
                            Text(item.1).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("对照：实验 03 在 Linux 的 jsc 上关闭 JIT")
                } footer: {
                    Text("1,000 篇笔记的内存工作区，x86 服务器。那里的「引用修改」包含建链接索引的时间，与这里的步骤一致。")
                }

                Section {
                    Text(DeviceInfo.summary).font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("链接语言服务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("复制结果", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = bench.reportText()
                    }
                }
            }
        }
    }
}
