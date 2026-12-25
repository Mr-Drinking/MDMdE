// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import MarkdownCore
import SwiftUI

/// 只读横幅上的编码菜单（ADR-007「编码」）：选一种，编辑区和预览当场换成那种读法，原件不动。
/// 常见的、整篇读得通的在外层，系统支持的其余编码收进「更多编码」，读不通的也列着，不能选。
struct EncodingMenu: View {
    let session: DocumentSession
    @State private var choices: EncodingChoices?

    var body: some View {
        let shown = session.encoding.shownAs
        let name = shown.flatMap { LegacyEncoding.named($0)?.name }
        Menu {
            if let choices {
                ForEach(choices.common) { row($0, shown: shown) }
                Menu("更多编码") {
                    ForEach(choices.more) { row($0, shown: shown) }
                    Section("无法完整读出这篇文稿") {
                        ForEach(choices.unreadable) { encoding in
                            Button(encoding.name) {}.disabled(true)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(name ?? "选择编码")
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
        }
        .buttonStyle(.bordered)
        .disabled(choices == nil || !session.canChooseEncoding)
        .accessibilityLabel("文字编码")
        .accessibilityValue(name ?? "未选择")
        .task(id: session.originalBytes) {
            // 原件换了，旧的那份不能再列着。换编码不换字节，不走这里
            choices = nil
            guard let bytes = session.originalBytes else { return }
            // 长稿按几十种编码各读一遍，要在后台做
            let found = await Task.detached(priority: .userInitiated) { EncodingChoices(for: bytes) }.value
            if !Task.isCancelled { choices = found }
        }
    }

    private func row(_ item: EncodingChoices.Item, shown: String?) -> some View {
        Toggle(isOn: Binding { item.id == shown } set: { _ in session.chooseEncoding(item.id) }) {
            Text(item.encoding.name)
            if item.isGuess { Text("推测") }
        }
    }
}
