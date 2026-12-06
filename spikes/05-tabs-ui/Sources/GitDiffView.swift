// 面向 Markdown 写作的差异视图（支持自动换行、词级高亮、统一/并排切换，可嵌入 Sheet 或作为独立标签页）。

import SwiftUI

struct StandaloneDiffView: View {
    let repoName: String
    let title: String
    let relativePath: String
    let oldText: String
    let newText: String
    let subtitle: String

    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var splitLayout = false

    private var lines: [DiffLine] {
        LineDiff.compute(old: oldText, new: newText)
    }

    private var fullDocPath: String {
        relativePath.hasPrefix(repoName + "/") ? relativePath : "\(repoName)/\(relativePath)"
    }

    var body: some View {
        let addedCount = lines.filter { $0.kind == .added }.count
        let removedCount = lines.filter { $0.kind == .removed }.count

        VStack(spacing: 0) {
            // 顶部信息栏
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(relativePath)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.head)
                    HStack(spacing: 8) {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("+\(addedCount)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.green)
                        Text("-\(removedCount)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.red)
                    }
                }
                Spacer()

                if sizeClass == .regular {
                    Picker("布局", selection: $splitLayout) {
                        Text("统一").tag(false)
                        Text("并排").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 120)
                }

                if model.texts[fullDocPath] != nil {
                    Button("编辑文稿") {
                        model.openDocument(fullDocPath)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(.secondarySystemGroupedBackground).ignoresSafeArea(edges: .horizontal))

            Divider()

            ScrollView {
                if splitLayout && sizeClass == .regular {
                    splitDiffBody
                } else {
                    unifiedDiffBody
                }
            }
            .background(Color(.systemBackground).ignoresSafeArea())
        }
    }

    private var unifiedDiffBody: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(lines) { line in
                HStack(alignment: .top, spacing: 8) {
                    Text(line.oldLineNumber.map(String.init) ?? "")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(width: 26, alignment: .trailing)

                    Text(line.newLineNumber.map(String.init) ?? "")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .frame(width: 26, alignment: .trailing)

                    Text(prefixSymbol(for: line.kind))
                        .font(.callout.monospaced().weight(.semibold))
                        .foregroundStyle(prefixColor(for: line.kind))
                        .frame(width: 12)

                    renderedLineText(line)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(rowBackground(for: line.kind))
            }
        }
        .padding(.vertical, 8)
    }

    private var splitDiffBody: some View {
        let oldLines = lines.filter { $0.kind != .added }
        let newLines = lines.filter { $0.kind != .removed }
        let maxRows = max(oldLines.count, newLines.count)

        return LazyVStack(spacing: 0) {
            ForEach(0..<maxRows, id: \.self) { index in
                HStack(alignment: .top, spacing: 0) {
                    splitCell(index < oldLines.count ? oldLines[index] : nil)
                    Divider()
                    splitCell(index < newLines.count ? newLines[index] : nil)
                }
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func splitCell(_ line: DiffLine?) -> some View {
        if let line {
            HStack(alignment: .top, spacing: 8) {
                Text((line.oldLineNumber ?? line.newLineNumber).map(String.init) ?? "")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .frame(width: 26, alignment: .trailing)
                renderedLineText(line)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(rowBackground(for: line.kind))
        } else {
            Color(.secondarySystemBackground).opacity(0.4)
                .frame(maxWidth: .infinity, minHeight: 24)
        }
    }

    private func renderedLineText(_ line: DiffLine) -> Text {
        if line.segments.isEmpty {
            return Text(line.text.isEmpty ? " " : line.text)
        }
        let highlightColor: Color = line.kind == .added ? .green.opacity(0.32) : .red.opacity(0.30)
        var combined = AttributedString()
        for seg in line.segments {
            var part = AttributedString(seg.text)
            if seg.emphasized {
                part.backgroundColor = highlightColor
            }
            combined.append(part)
        }
        return Text(combined)
    }

    private func prefixSymbol(for kind: DiffLine.Kind) -> String {
        switch kind {
        case .added: return "+"
        case .removed: return "-"
        case .context: return " "
        }
    }

    private func prefixColor(for kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: return .green
        case .removed: return .red
        case .context: return .clear
        }
    }

    private func rowBackground(for kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: return Color.green.opacity(0.11)
        case .removed: return Color.red.opacity(0.11)
        case .context: return Color.clear
        }
    }
}
