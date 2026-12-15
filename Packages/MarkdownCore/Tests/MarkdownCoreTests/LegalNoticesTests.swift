// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

import Foundation
import XCTest
@testable import MarkdownCore

final class LegalNoticesTests: XCTestCase {

    /// 仓库根目录：本文件在 Packages/MarkdownCore/Tests/MarkdownCoreTests/ 下
    private let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func withoutWhitespace(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { !$0.properties.isWhitespace }))
    }

    // MARK: - 还原硬折行

    func testJoinsSoftWrappedLinesIntoParagraphs() {
        let text = """
        Copyright (c) 2014 Example Author

        Permission is hereby granted, free of charge, to any person obtaining
        a copy of this software and associated documentation files (the
        "Software"), to deal in the Software without restriction.

        The above copyright notice and this permission notice shall be
        included in all copies or substantial portions of the Software.
        """
        XCTAssertEqual(HardWrapText.unwrap(text), """
        Copyright (c) 2014 Example Author

        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction.

        The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
        """)
    }

    func testKeepsListItemsAndCopyrightLines() {
        let text = """
        Copyright 2010-2020 Mike Bostock
        Copyright 2021 Another Contributor
        All rights reserved.

        Redistribution and use in source and binary forms, with or without
        modification, are permitted provided that the following conditions are met:
        * Redistributions of source code must retain the above copyright notice,
          this list of conditions and the following disclaimer.
        * Redistributions in binary form must reproduce the above copyright notice,
          this list of conditions and the following disclaimer in the documentation.
        """
        XCTAssertEqual(HardWrapText.unwrap(text), """
        Copyright 2010-2020 Mike Bostock
        Copyright 2021 Another Contributor
        All rights reserved.

        Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:
        * Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
        * Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation.
        """)
    }

    func testNumberedContinuationIsNotAListItem() {
        // GPLv3 第 5 条 b)：句中折行恰好以「7.  」开头，要接回去；以冒号结束的下一行「(1) 」才是新的一项
        let text = """
            b) The work must carry prominent notices stating that it is
            released under this License and any conditions added under section
            7.  This requirement modifies the requirement in section 4 to
            "keep intact all notices".

          Developers that use the GNU GPL protect your rights with two steps:
        (1) assert copyright on the software, and (2) offer you this License
        giving you legal permission to copy, distribute and/or modify it.
        """
        XCTAssertEqual(HardWrapText.unwrap(text), """
        b) The work must carry prominent notices stating that it is released under this License and any conditions added under section 7.  This requirement modifies the requirement in section 4 to "keep intact all notices".

        Developers that use the GNU GPL protect your rights with two steps:
        (1) assert copyright on the software, and (2) offer you this License giving you legal permission to copy, distribute and/or modify it.
        """)
    }

    func testLowercaseCopyrightMidSentenceIsJoined() {
        let text = """
              "Work" shall mean the work of authorship, whether in Source or
              Object form, made available under the License, as indicated by a
              copyright notice that is included in or attached to the work.
        """
        XCTAssertEqual(HardWrapText.unwrap(text),
                       "\"Work\" shall mean the work of authorship, whether in Source or Object form, made available under the License, as indicated by a copyright notice that is included in or attached to the work.")
    }

    func testLeavesTextWithoutHardWrapsAlone() {
        // 每段一行、没有硬折行：只统一换行符、去掉行首行尾空白，不接行
        let text = "Short title\r\nSecond line\r\n\r\n\r\n  A paragraph that is written on one single line, however long it happens to be, with no wrapping at all.  \rLast"
        XCTAssertEqual(HardWrapText.unwrap(text), """
        Short title
        Second line

        A paragraph that is written on one single line, however long it happens to be, with no wrapping at all.
        Last
        """)
    }

    func testJoinerOmitsSpaceNextToCJK() {
        XCTAssertEqual(HardWrapText.joiner(after: "中文许可证", before: "的下一行"), "")
        XCTAssertEqual(HardWrapText.joiner(after: "English", before: "next"), " ")
        // 中西文之间不插空格：间距交给系统排版（AGENTS.md「已知的坑」）
        XCTAssertEqual(HardWrapText.joiner(after: "中文", before: "next"), "")
        XCTAssertEqual(HardWrapText.joiner(after: "写作编辑器」，", before: "以及作者名"), "")
        XCTAssertEqual(HardWrapText.joiner(after: "Markdown Editor」，", before: "and"), "")
    }

    // MARK: - Markdown 法律文本

    func testMarkdownBlocks() {
        let md = """
        # Title

        First paragraph that wraps
        onto a second line with `code`.

        - Item one that wraps
          onto two lines.
        - **Item two.**

        ---

        ## 中文说明（以上面的英文为准）

        中文段落的第一行，
        接着第二行。
        """
        XCTAssertEqual(LegalMarkdown.blocks(md), [
            .init(kind: .heading(level: 1), text: "Title"),
            .init(kind: .paragraph, text: "First paragraph that wraps onto a second line with `code`."),
            .init(kind: .bullet, text: "Item one that wraps onto two lines."),
            .init(kind: .bullet, text: "**Item two.**"),
            .init(kind: .heading(level: 2), text: "中文说明（以上面的英文为准）"),
            .init(kind: .paragraph, text: "中文段落的第一行，接着第二行。"),
        ])
        XCTAssertNil(LegalMarkdown.headingLevel("#hashtag"))
        XCTAssertNil(LegalMarkdown.headingLevel("####### seven"))
        XCTAssertTrue(LegalMarkdown.isThematicBreak("- - -"))
        XCTAssertFalse(LegalMarkdown.isThematicBreak("-- not a rule"))
    }

    /// App 显示的两份 Markdown 法律文本：结构对得上，切块只动空白和块标记，不丢字
    func testRepositoryLegalMarkdown() throws {
        for (name, firstHeading) in [("LINKING-EXCEPTION.md", "MDMdE Linking Exception for libgit2"),
                                     ("TRADEMARKS.md", "Names, Icon, and Branding Assets / 名称、图标与品牌素材")] {
            let md = try String(contentsOf: repoRoot.appendingPathComponent(name), encoding: .utf8)
            let blocks = LegalMarkdown.blocks(md)
            XCTAssertEqual(blocks.first, .init(kind: .heading(level: 1), text: firstHeading), name)
            XCTAssertTrue(blocks.contains(.init(kind: .heading(level: 2), text: "中文说明（以上面的英文为准）")), name)

            let source = md.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
                var s = HardWrapText.trimmingLeadingWhitespace(String(line))
                if LegalMarkdown.isThematicBreak(s) { return "" }
                if let level = LegalMarkdown.headingLevel(s) { s = String(s.dropFirst(level)) }
                if HardWrapText.startsWithBullet(s) { s = String(s.dropFirst(2)) }
                return s
            }.joined()
            XCTAssertEqual(withoutWhitespace(blocks.map(\.text).joined()), withoutWhitespace(source), name)
        }
        let trademarks = try String(contentsOf: repoRoot.appendingPathComponent("TRADEMARKS.md"), encoding: .utf8)
        XCTAssertEqual(LegalMarkdown.blocks(trademarks).filter { $0.kind == .bullet }.count, 16)
    }

    func testListMarkers() {
        for s in ["- item", "* item", "• item", "1. item", "12) item", "(a) item", "(iv) item", "a) item", "b. item"] {
            XCTAssertTrue(HardWrapText.startsWithBullet(s) || HardWrapText.startsWithEnumerator(s), s)
        }
        for s in ["-item", "2014-2015, Felix", "e.g. this", "U.S. law", "(Don't include", "Apache License"] {
            XCTAssertFalse(HardWrapText.startsWithBullet(s) || HardWrapText.startsWithEnumerator(s), s)
        }
    }

    /// 只改空白，不改文字：GPL 全文和构建产物里的每一份第三方许可证，去掉全部空白后还原前后一字不差
    func testUnwrapOnlyChangesWhitespaceOnRealLicenses() throws {
        let gpl = try String(contentsOf: repoRoot.appendingPathComponent("LICENSE"), encoding: .utf8)
        XCTAssertEqual(withoutWhitespace(HardWrapText.unwrap(gpl)), withoutWhitespace(gpl))
        XCTAssertTrue(HardWrapText.unwrap(gpl).hasPrefix("GNU GENERAL PUBLIC LICENSE\nVersion 3, 29 June 2007\n\n"))

        let notices = try ThirdPartyNotices.decode(Data(contentsOf: previewNoticesURL))
        for component in notices.components {
            for license in component.texts {
                XCTAssertEqual(withoutWhitespace(HardWrapText.unwrap(license.text)), withoutWhitespace(license.text),
                               "\(component.id) \(license.file)")
            }
        }
    }

    // MARK: - 第三方声明清单

    private var previewNoticesURL: URL {
        repoRoot.appendingPathComponent("spikes/02-preview-web/dist/third-party-notices.json")
    }

    /// App 读的就是这份构建产物：格式要和 scripts/third-party-notices.mjs 的输出对得上
    func testDecodesPreviewBuildOutput() throws {
        let notices = try ThirdPartyNotices.decode(Data(contentsOf: previewNoticesURL))
        XCTAssertEqual(notices.generator, "spikes/02-preview-web/build.mjs")
        XCTAssertFalse(notices.components.isEmpty)

        // AGENTS.md 第 5 条的白名单；OFL-1.1 和 LPPL-1.3c（GUST 字体许可证，即 GFL）只对字体放行（ADR-009）
        let allowed: Set<String> = ["MIT", "ISC", "0BSD", "BSD-2-Clause", "BSD-3-Clause", "Zlib", "BSL-1.0",
                                    "Unlicense", "CC0-1.0", "PSF-2.0", "Apache-2.0", "MPL-2.0"]
        let fontsOnly: Set<String> = ["OFL-1.1", "LPPL-1.3c"]
        var ids = Set<String>()
        for c in notices.components {
            XCTAssertTrue(ids.insert(c.id).inserted, "重复的组件 \(c.id)")
            if fontsOnly.contains(c.license) {
                XCTAssertTrue(c.homepage.hasPrefix("https://ctan.org/pkg/"), "\(c.id) 的许可证 \(c.license) 只对字体放行")
            } else {
                XCTAssertTrue(allowed.contains(c.license), "\(c.id) 的许可证 \(c.license) 不在白名单里")
            }
            XCTAssertFalse(c.files.isEmpty, c.id)
            XCTAssertFalse(c.texts.isEmpty, "\(c.id) 没有许可证全文")
            for t in c.texts {
                XCTAssertFalse(t.text.isEmpty, "\(c.id) \(t.file)")
                XCTAssertFalse(t.file.hasSuffix(".js") || t.file.hasSuffix(".mjs"), "\(c.id) 把脚本 \(t.file) 当成了许可证")
            }
        }
        XCTAssertTrue(notices.components.contains { $0.name == "markdown-it" })
        // MathJax 文件里的字形按原字体的许可证另列（ADR-009）
        XCTAssertTrue(notices.components.contains { $0.name.hasPrefix("New Computer Modern") && $0.license == "LPPL-1.3c" })
        XCTAssertTrue(notices.components.contains { $0.name.hasPrefix("AMS msam10") && $0.license == "OFL-1.1" })
        XCTAssertFalse(notices.components.contains { $0.name == "elkjs" }, "ELK 不应打进预览页（ADR-009）")
    }

    func testLicenseDescriptionNotesDualLicenseChoice() throws {
        let json = """
        {"generator":"g","components":[
          {"name":"dompurify","version":"3.5.1","license":"Apache-2.0","licenseExpression":"(MPL-2.0 OR Apache-2.0)",
           "homepage":"https://github.com/cure53/DOMPurify","files":["preview.js"],"texts":[{"file":"LICENSE","text":"x"}]},
          {"name":"d3","version":"7.9.2","license":"ISC","licenseExpression":"ISC","homepage":"","files":["vendor/mermaid.min.js"],
           "texts":[{"file":"LICENSE","text":"y"}]}
        ]}
        """
        let notices = try ThirdPartyNotices.decode(Data(json.utf8))
        XCTAssertEqual(notices.components[0].licenseDescription, "Apache-2.0（原文(MPL-2.0 OR Apache-2.0)，选用Apache-2.0）")
        XCTAssertEqual(notices.components[1].licenseDescription, "ISC")
        XCTAssertEqual(notices.components[1].id, "d3@7.9.2")
    }
}
