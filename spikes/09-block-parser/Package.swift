// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BlockParserSpike",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "BlockParser"),
        .executableTarget(name: "blocks", dependencies: ["BlockParser"]),
    ]
)
