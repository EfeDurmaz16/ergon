// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Coverage",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Coverage")
    ]
)
