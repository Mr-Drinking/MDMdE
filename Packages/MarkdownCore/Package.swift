// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// 纯逻辑包：不依赖 UIKit，macOS 和 Linux 上都能用 `swift test` 验证。
// Swift 6 语言模式（ADR-014）。不设默认隔离：纯逻辑任何线程都能调用，语言服务、字数统计可能在后台用到；
// 文稿会话和会话池显式标 @MainActor。
import PackageDescription

let package = Package(
    name: "MarkdownCore",
    products: [
        .library(name: "MarkdownCore", targets: ["MarkdownCore"]),
    ],
    targets: [
        .target(name: "MarkdownCore"),
        .testTarget(
            name: "MarkdownCoreTests",
            dependencies: ["MarkdownCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
