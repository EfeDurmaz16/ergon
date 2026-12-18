// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "Pantry",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Pantry")
    ]
)
