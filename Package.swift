// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Backroom",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-cmark", exact: "0.9.0"),
    ],
    targets: [
        .executableTarget(
            name: "Backroom",
            dependencies: [
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
            ],
            path: "Sources/Backroom")
    ]
)
