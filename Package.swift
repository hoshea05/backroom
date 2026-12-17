// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Backroom",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Backroom", path: "Sources/Backroom")
    ]
)
