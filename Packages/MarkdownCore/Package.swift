// swift-tools-version: 5.9
// 纯逻辑包：不依赖 UIKit，macOS 和 Linux 上都能用 `swift test` 验证。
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
    ]
)
