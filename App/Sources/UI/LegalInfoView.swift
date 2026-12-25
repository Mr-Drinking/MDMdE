// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 设置 → 关于 → 法律信息。
// - GPLv3 第 5(d) 条要求的「适当的法律声明」：版权、不提供担保、可以按 GPL 再分发、怎样看到许可证全文；
// - 第 6 条：从哪里取得对应的源代码；
// - 第 7 条的附加许可与附加条款：libgit2 链接例外、名称与品牌；
// - 第三方组件（预览页打包的开源库）各自的许可证全文。
// 全文都从 App 包里读：LICENSE、LINKING-EXCEPTION.md、TRADEMARKS.md 由 project.yml 打进包；
// 第三方清单是预览页构建时生成的 dist/third-party-notices.json（scripts/third-party-notices.mjs）。
// 纯文本的还原折行、Markdown 的切块与清单的解码在 MarkdownCore（LegalNotices.swift），这里只管显示。

import MarkdownCore
import SwiftUI

/// 法律信息用到的资源，读不到时返回 nil，由界面提示「App 包里缺少……」
enum LegalResources {
    static let sourceCodeURL = URL(string: "https://github.com/Mr-Drinking/MDMdE")!

    static func text(_ name: String, extension ext: String? = nil) -> String? {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// 移植进来的 Chromium 代码（MarkdownCore/ScrollChromeModel.swift，顶栏随滚动收起）的版权声明与许可证。
    /// BSD-3-Clause 要求以二进制分发时在随附材料里重现它（取自 chromium/chromium 主干的 LICENSE，2026-12-10）
    static let chromiumNotice = """
        Copyright 2015 The Chromium Authors

        Redistribution and use in source and binary forms, with or without
        modification, are permitted provided that the following conditions are
        met:

           * Redistributions of source code must retain the above copyright
        notice, this list of conditions and the following disclaimer.
           * Redistributions in binary form must reproduce the above
        copyright notice, this list of conditions and the following disclaimer
        in the documentation and/or other materials provided with the
        distribution.
           * Neither the name of Google LLC nor the names of its
        contributors may be used to endorse or promote products derived from
        this software without specific prior written permission.

        THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
        "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
        LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
        A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
        OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
        SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
        LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
        DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
        THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
        (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
        OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
        """

    /// 移植进来的 VS Code 代码（MarkdownCore/ListEditing.swift，列表里的回车、退格、Tab）的版权声明与许可证。
    /// 出自 npm 包 @vscode/markdown-editor，包里没带全文，取自 VS Code 1.151.1 的 ThirdPartyNotices.txt 里它那一条（2026-12-25）
    static let vscodeNotice = """
        MIT License

        Copyright (c) Microsoft Corporation.

        Permission is hereby granted, free of charge, to any person obtaining a copy
        of this software and associated documentation files (the "Software"), to deal
        in the Software without restriction, including without limitation the rights
        to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
        copies of the Software, and to permit persons to whom the Software is
        furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all
        copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
        IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
        FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
        AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
        LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
        OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
        SOFTWARE
        """

    /// 移植进来的 VS Code 代码（MarkdownCore/FuzzyMatch.swift，写链接时筛候选的打分）的版权声明与许可证，取自 VS Code 1.151.1 仓库的 LICENSE.txt。
    /// 和上面那份分开放：版权那一行不一样
    static let vscodeMatchingNotice = """
        MIT License

        Copyright (c) 2015 - present Microsoft Corporation

        Permission is hereby granted, free of charge, to any person obtaining a copy
        of this software and associated documentation files (the "Software"), to deal
        in the Software without restriction, including without limitation the rights
        to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
        copies of the Software, and to permit persons to whom the Software is
        furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all
        copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
        IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
        FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
        AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
        LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
        OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
        SOFTWARE.
        """

    /// 移植进来的 markdown-it 代码（MarkdownCore/BlockParser.swift，文稿怎么切成段落、标题、列表）的版权声明与许可证，取自 npm 包 15.0.3 的 LICENSE。
    /// 脚注那一条规则出自 markdown-it-footnote 4.0.0，许可证的文字一样，只有年份不同
    static let markdownItNotice = """
        Copyright (c) 2014 Vitaly Puzrin, Alex Kocharin.

        Permission is hereby granted, free of charge, to any person
        obtaining a copy of this software and associated documentation
        files (the "Software"), to deal in the Software without
        restriction, including without limitation the rights to use,
        copy, modify, merge, publish, distribute, sublicense, and/or sell
        copies of the Software, and to permit persons to whom the
        Software is furnished to do so, subject to the following
        conditions:

        The above copyright notice and this permission notice shall be
        included in all copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
        EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
        OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
        NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
        HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
        WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
        FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
        OTHER DEALINGS IN THE SOFTWARE.

        markdown-it-footnote:
        Copyright (c) 2014-2015 Vitaly Puzrin, Alex Kocharin.
        """

    /// 第三方声明清单：第一次用到时读一次
    static let thirdPartyNotices: ThirdPartyNotices? = {
        guard let url = Bundle.main.url(forResource: "third-party-notices", withExtension: "json", subdirectory: "dist"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? ThirdPartyNotices.decode(data)
    }()
}

struct LegalInfoView: View {
    var body: some View {
        Form {
            Section {
                Text("© 2026 Mr. Drinking")
                Text("斟酌（MDMdE）是自由软件：你可以按自由软件基金会发布的GNU通用公共许可证第3版（GPL-3.0-only）再分发和修改它。")
                Text("发布它是希望它有用，但不提供任何担保，连适销性或适用于特定用途的默示担保也没有。详见许可证全文。")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("上面的中文是说明，以英文原文和许可证全文为准：")
                    Text(verbatim: "This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, version 3. This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.")
                }
            }

            Section("许可证与附加条款") {
                NavigationLink("GNU通用公共许可证第3版（英文全文）") {
                    LegalPlainTextView(title: "GPL-3.0", text: LegalResources.text("LICENSE"), missing: "LICENSE")
                }
                NavigationLink("libgit2链接例外（GPL第7条附加许可）") {
                    LegalMarkdownView(title: "libgit2链接例外", markdown: LegalResources.text("LINKING-EXCEPTION", extension: "md"),
                                      missing: "LINKING-EXCEPTION.md")
                }
                NavigationLink("名称、图标与品牌素材") {
                    LegalMarkdownView(title: "名称与品牌", markdown: LegalResources.text("TRADEMARKS", extension: "md"),
                                      missing: "TRADEMARKS.md")
                }
            }

            Section {
                Link(destination: LegalResources.sourceCodeURL) {
                    Label("源代码", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            } footer: {
                Text("当前版本\(AppVersion.displayString)。按GPL第6条，可以从这里取得与本App对应的完整源代码。")
            }

            Section {
                NavigationLink {
                    ThirdPartyNoticesView(notices: LegalResources.thirdPartyNotices)
                } label: {
                    LabeledContent("第三方组件", value: LegalResources.thirdPartyNotices.map { "\($0.components.count)个" } ?? "")
                }
            } footer: {
                Text("预览页里打包的开源组件，各按自己的许可证提供，不属于斟酌自己的GPL代码。")
            }

            Section {
                NavigationLink("Chromium（顶栏随滚动收起）") {
                    LegalPlainTextView(title: "Chromium", text: LegalResources.chromiumNotice, missing: "")
                }
                NavigationLink("VS Code（列表里的回车、退格和Tab）") {
                    LegalPlainTextView(title: "VS Code", text: LegalResources.vscodeNotice, missing: "")
                }
                NavigationLink("VS Code（写链接时筛候选）") {
                    LegalPlainTextView(title: "VS Code", text: LegalResources.vscodeMatchingNotice, missing: "")
                }
                NavigationLink("markdown-it（认标题、列表和代码块）") {
                    LegalPlainTextView(title: "markdown-it", text: LegalResources.markdownItNotice, missing: "")
                }
            } header: {
                Text("移植的代码")
            } footer: {
                Text("从Chromium移植成Swift的部分按BSD-3-Clause许可证提供，从VS Code、markdown-it移植的按MIT许可证提供。")
            }
        }
        .navigationTitle("法律信息")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// App 包里缺文件时的提示（正常构建不会出现）
private struct MissingResourceView: View {
    let name: String

    var body: some View {
        ContentUnavailableView("App包里缺少\(name)", systemImage: "doc.questionmark")
    }
}

/// 按固定列宽硬折行的纯文本（GPL 全文）：还原成自然段，按屏幕宽度折行，可以选中拷贝
struct LegalPlainTextView: View {
    let title: String
    let missing: String
    private let paragraphs: [String]?

    init(title: String, text: String?, missing: String) {
        self.title = title
        self.missing = missing
        self.paragraphs = text.map { HardWrapText.unwrap($0).components(separatedBy: "\n\n") }
    }

    var body: some View {
        Group {
            if let paragraphs {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(paragraphs.indices, id: \.self) { i in
                            Text(paragraphs[i])
                                .font(.footnote)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding()
                }
            } else {
                MissingResourceView(name: missing)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 仓库里的 Markdown 法律文本（链接例外、名称与品牌）：块结构由 MarkdownCore 切分，行内的加粗、代码用系统解析
struct LegalMarkdownView: View {
    let title: String
    let missing: String
    private let blocks: [LegalMarkdown.Block]?

    init(title: String, markdown: String?, missing: String) {
        self.title = title
        self.missing = missing
        self.blocks = markdown.map(LegalMarkdown.blocks)
    }

    var body: some View {
        Group {
            if let blocks {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(blocks.indices, id: \.self) { i in
                            blockView(blocks[i])
                        }
                    }
                    .padding()
                }
            } else {
                MissingResourceView(name: missing)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func blockView(_ block: LegalMarkdown.Block) -> some View {
        switch block.kind {
        case .heading(let level):
            Text(inline(block.text))
                .font(level <= 1 ? Font.title3.weight(.semibold) : Font.headline)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .paragraph:
            Text(inline(block.text))
                .font(.subheadline)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .bullet:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•")
                Text(inline(block.text))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
        }
    }

    /// 行内 Markdown（加粗、代码、链接）交给系统解析；解析失败就原样显示
    private func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// 第三方组件清单
struct ThirdPartyNoticesView: View {
    let notices: ThirdPartyNotices?
    @State private var query = ""

    private var filtered: [ThirdPartyNotices.Component] {
        guard let notices else { return [] }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return notices.components }
        return notices.components.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.license.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        Group {
            if notices != nil {
                List {
                    Section {
                        ForEach(filtered) { component in
                            NavigationLink {
                                ThirdPartyComponentView(component: component)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(component.name)
                                    Text("\(component.version) · \(component.license)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } footer: {
                        Text("这些组件随预览页一起分发，各按自己的许可证提供。点开可以看许可证全文。")
                    }
                }
                .searchable(text: $query, prompt: "组件名或许可证")
            } else {
                MissingResourceView(name: "第三方声明（dist/third-party-notices.json）")
            }
        }
        .navigationTitle("第三方组件")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 一个第三方组件：版本、许可证、来源，和包里自带的许可证全文
struct ThirdPartyComponentView: View {
    let component: ThirdPartyNotices.Component

    var body: some View {
        List {
            Section {
                LabeledContent("版本", value: component.version)
                LabeledContent("许可证", value: component.licenseDescription)
                LabeledContent("所在文件", value: component.files.joined(separator: "、"))
                if !component.homepage.isEmpty, let url = URL(string: component.homepage) {
                    Link("来源", destination: url)
                }
            }
            ForEach(component.texts, id: \.file) { license in
                Section(license.file) {
                    Text(HardWrapText.unwrap(license.text))
                        .font(.footnote)
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle(component.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
