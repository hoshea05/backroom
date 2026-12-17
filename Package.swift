// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Backroom",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/gonzalezreal/swift-markdown-ui", exact: "2.4.1"),
    ],
    targets: [
        .executableTarget(
            name: "Backroom",
            dependencies: [.product(name: "MarkdownUI", package: "swift-markdown-ui")],
            path: "Sources/Backroom")
    ]
)
