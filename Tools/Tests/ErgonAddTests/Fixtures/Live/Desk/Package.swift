// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Desk",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Desk")
    ]
)
